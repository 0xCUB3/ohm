import Foundation
import os

/// Owns session-state eligibility and pending copies without retaining pages.
/// The platform supplies a page only while capturing its opaque engine state.
@MainActor
final class BrowserTabStateCoordinator {
    // MARK: - Types

    /// Scoped to a single synchronous page opening. Never cached across selections.
    struct Restoration {
        let assignment: BrowserTabRuntimeAssignment
        let url: URL
        let envelope: BrowserTabStateEnvelope?

        @MainActor
        func stillShowsTab(in browser: BrowserStore) -> Bool {
            guard let space = browser.spaceModel(matching: assignment.spaceAssignment),
                let tab = space.shownTab(assignment.tabID)
            else { return false }
            return tab.url.flatMap(URL.init(address:)) == url
        }
    }

    /// A tab's kept state on its way to the page that opens next. A pending
    /// copy answers at once; the archive's file is read and decoded off the
    /// main thread, and a tab's own opening awaits it.
    @MainActor
    struct Read {
        // MARK: - Variables

        let assignment: BrowserTabRuntimeAssignment
        let url: URL
        fileprivate let revision: Int
        private let found: OSAllocatedUnfairLock<BrowserTabStateEnvelope?>
        private let isFinished: OSAllocatedUnfairLock<Bool>
        private let work: DispatchWorkItem?
        /// Holds `work`, which itself may be waited for only once.
        private let group = DispatchGroup()

        /// True when the state was in memory, so nothing needs awaiting.
        var isImmediate: Bool { work == nil }

        // MARK: - Initializers

        fileprivate init(
            assignment: BrowserTabRuntimeAssignment, url: URL, revision: Int, envelope: BrowserTabStateEnvelope?
        ) {
            self.assignment = assignment
            self.url = url
            self.revision = revision
            found = OSAllocatedUnfairLock(initialState: envelope)
            isFinished = OSAllocatedUnfairLock(initialState: true)
            work = nil
        }

        fileprivate init(
            assignment: BrowserTabRuntimeAssignment, url: URL, revision: Int, archive: any BrowserTabStateArchiving
        ) {
            self.assignment = assignment
            self.url = url
            self.revision = revision
            let found = OSAllocatedUnfairLock(initialState: BrowserTabStateEnvelope?.none)
            let isFinished = OSAllocatedUnfairLock(initialState: false)
            let work = DispatchWorkItem { @Sendable in
                defer { isFinished.withLock { $0 = true } }
                guard let data = archive.archivedState(profileID: assignment.profileID, tabID: assignment.tabID),
                    let envelope = BrowserTabStateEnvelope.decode(data), envelope.isReadable,
                    SamePage.restoresArchivedState(archivedURL: envelope.url, tabURL: url)
                else { return }
                found.withLock { $0 = envelope }
            }
            self.found = found
            self.isFinished = isFinished
            self.work = work
            DispatchQueue.global(qos: .userInitiated).async(group: group, execute: work)
        }

        // MARK: - Actions

        func answers(_ assignment: BrowserTabRuntimeAssignment, expecting url: URL?) -> Bool {
            self.assignment == assignment && self.url == url
        }

        /// Returns once the state is in memory, or the read was cancelled.
        func finished() async {
            guard work != nil, !isFinished.withLock({ $0 }) else { return }
            await withCheckedContinuation { continuation in
                group.notify(queue: .main) { [isFinished] in
                    isFinished.withLock { $0 = true }
                    continuation.resume()
                }
            }
        }

        /// What the read found, waiting for it only when it is still under way.
        func restoration() -> Restoration {
            if !isFinished.withLock({ $0 }) { group.wait() }
            return Restoration(assignment: assignment, url: url, envelope: found.withLock { $0 })
        }

        /// Skips a file nobody needs any longer. Nothing kept is lost.
        func cancel() { work?.cancel() }
    }

    // MARK: - Variables

    private let archive: (any BrowserTabStateArchiving)?
    private var pendingCopies: [BrowserTabRuntimeAssignment: BrowserTabStateEnvelope] = [:]
    private var lastPrunedTabIDsByProfileID: [UUID: Set<UUID>] = [:]
    private var tabIDsArchivedSincePrune: Set<UUID> = []
    /// Moves whenever a tab's kept state changes, which outdates earlier reads.
    private var revision = 0

    var archivesResidentPages: Bool { archive != nil }

    // MARK: - Initializers

    init(archive: (any BrowserTabStateArchiving)?) {
        self.archive = archive
    }

    // MARK: - Actions - Copies

    func retainCopies(for tabIDs: Set<UUID>) {
        pendingCopies = pendingCopies.filter { tabIDs.contains($0.key.tabID) }
    }

    func retainCopies(matching assignments: Set<BrowserTabRuntimeAssignment>) {
        pendingCopies = pendingCopies.filter { assignments.contains($0.key) }
    }

    /// Keeps what the copy `assignment` opens with: its engine state, the
    /// core's history, or both. A page with no engine state yet still has the
    /// history the core keeps for it.
    func prepareCopy(_ state: Data?, url: URL?, history: Data?, for assignment: BrowserTabRuntimeAssignment) {
        guard state != nil || history != nil else { return }
        revision &+= 1
        pendingCopies[assignment] = BrowserTabStateEnvelope(
            interactionState: state ?? Data(), url: url, history: history)
    }

    // MARK: - Actions - Archiving

    func archivePage(_ page: BrowserPlatformPage, for tabID: UUID) {
        archivePage(page, showing: page.live.documentURL, for: tabID)
    }

    /// Archives the page's state as showing `url`, for a page whose live state
    /// the core no longer holds.
    func archivePage(_ page: BrowserPlatformPage, showing url: URL?, for tabID: UUID) {
        // WebKit drives adopted popups; they are never persisted as user tabs.
        guard let archive, !page.wasOpenedAsPopup else { return }
        // The core keeps the page's history whether or not its engine has
        // state to keep yet, as before its first document commits. Such a
        // page keeps the engine state its archive already holds, so an empty
        // renderer never replaces a useful one.
        let history = page.corePage.archivedHistory
        var state = page.interactionState
        var shown = url
        if state == nil, history != nil,
            let kept = archive.archivedState(profileID: page.profileID, tabID: tabID)
                .flatMap(BrowserTabStateEnvelope.decode),
            kept.isRestorable
        {
            state = kept.interactionState
            shown = kept.url
        }
        guard state != nil || history != nil else { return }
        revision &+= 1
        tabIDsArchivedSincePrune.insert(tabID)
        archive.archive(
            interactionState: state ?? Data(),
            url: shown,
            history: history,
            profileID: page.profileID,
            tabID: tabID
        )
    }

    // MARK: - Actions - Opening

    /// Starts reading what is kept for the tab, or answers nil when it shows no
    /// address or nothing can be kept for it.
    func beginReading(for assignment: BrowserTabRuntimeAssignment, expecting url: URL?) -> Read? {
        guard let url else { return nil }
        if let pending = pendingCopies[assignment],
            SamePage.restoresArchivedState(archivedURL: pending.url, tabURL: url)
        {
            return Read(assignment: assignment, url: url, revision: revision, envelope: pending)
        }
        guard let archive else {
            guard pendingCopies[assignment] != nil else { return nil }
            return Read(assignment: assignment, url: url, revision: revision, envelope: nil)
        }
        return Read(assignment: assignment, url: url, revision: revision, archive: archive)
    }

    /// False once any tab's state was kept or removed after `read` began, so
    /// what it found may no longer be what the tab should open with.
    func isCurrent(_ read: Read) -> Bool { read.revision == revision }

    /// True for a tab opened since the last sweep, which left no file for it,
    /// when nothing was kept for it since. Its page opens without a read. Only
    /// holds where one coordinator writes to the archive, as on the Mac.
    func hasNothingKept(for assignment: BrowserTabRuntimeAssignment) -> Bool {
        guard let swept = lastPrunedTabIDsByProfileID[assignment.profileID] else { return false }
        return !swept.contains(assignment.tabID) && !tabIDsArchivedSincePrune.contains(assignment.tabID)
            && pendingCopies[assignment] == nil
    }

    /// A refusal to open leaves a pending copy intact. History and engine state
    /// must both come from this read, including when it found no archive.
    func restoreHistory(
        _ read: Read?, for assignment: BrowserTabRuntimeAssignment, expecting url: URL?, in browser: BrowserStore
    ) -> Restoration? {
        guard let read, let url else { return nil }
        let restoration = read.restoration()
        guard restoration.assignment == assignment, restoration.url == url, restoration.stillShowsTab(in: browser)
        else {
            return nil
        }
        if let history = restoration.envelope?.history {
            browser.restoreTabHistory(history, in: assignment.spaceID, for: assignment.tabID)
        }
        return restoration
    }

    func consume(
        _ restoration: Restoration?, for assignment: BrowserTabRuntimeAssignment, expecting url: URL,
        in browser: BrowserStore? = nil
    ) -> Data? {
        guard let restoration, restoration.assignment == assignment, restoration.url == url else { return nil }
        if let browser, !restoration.stillShowsTab(in: browser) { return nil }
        pendingCopies.removeValue(forKey: assignment)
        guard let envelope = restoration.envelope, envelope.isRestorable else { return nil }
        return envelope.interactionState
    }

    /// The back and forward history the tab's pending copy or archive keeps,
    /// when it still shows `url`, which the core takes back before the tab's
    /// page opens. Leaves the engine history for the page to restore.
    func history(for assignment: BrowserTabRuntimeAssignment, expecting url: URL) -> Data? {
        beginReading(for: assignment, expecting: url)?.restoration().envelope?.history
    }

    func interactionState(
        for assignment: BrowserTabRuntimeAssignment,
        expecting url: URL,
        consumePendingCopy: Bool = true
    ) -> Data? {
        let restoration = beginReading(for: assignment, expecting: url)?.restoration()
        if consumePendingCopy { return consume(restoration, for: assignment, expecting: url) }
        guard let envelope = restoration?.envelope, envelope.isRestorable else { return nil }
        return envelope.interactionState
    }

    // MARK: - Actions - Removal

    /// Only membership changes warrant another directory sweep. Closed tabs
    /// retain state until they leave both the live and archived tab collections.
    func prune(keeping tabIDsByProfileID: [UUID: Set<UUID>]) {
        guard let archive, !tabIDsByProfileID.isEmpty,
            tabIDsByProfileID != lastPrunedTabIDsByProfileID
        else { return }
        lastPrunedTabIDsByProfileID = tabIDsByProfileID
        tabIDsArchivedSincePrune.removeAll()
        archive.pruneStates(keeping: tabIDsByProfileID)
    }

    func discardState(matching assignment: BrowserTabRuntimeAssignment) {
        removeState(profileID: assignment.profileID, tabID: assignment.tabID)
    }

    func removeState(profileID: UUID, tabID: UUID) {
        revision &+= 1
        pendingCopies = pendingCopies.filter { $0.key.profileID != profileID || $0.key.tabID != tabID }
        archive?.removeState(profileID: profileID, tabID: tabID)
    }

    func removeStates(profileID: UUID) {
        revision &+= 1
        pendingCopies = pendingCopies.filter { $0.key.profileID != profileID }
        archive?.removeStates(profileID: profileID)
    }

    func flushPendingWrites() async {
        await archive?.flushPendingWrites()
    }
}
