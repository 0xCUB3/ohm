import Foundation
import OhmPageProbe

/// The pages an agent explores out of the person's sight: each has the profile, Space and engine of the tab it copies,
/// and no window, tab or history of its own. The core keeps them from asking the person anything or opening windows,
/// and they play nothing aloud.
@MainActor
final class OhmHiddenCopies {
    // MARK: - Types

    private struct Copy {
        let lease: BrowserTransientPageLease
        /// What it was opened with, before any redirect.
        let address: URL
        let openedAt: Date
    }

    // MARK: - Variables

    private var copies: [UUID: Copy] = [:]

    // MARK: - Actions - Copies

    /// The copies open now, oldest first.
    var ids: [UUID] { copies.sorted { $0.value.openedAt < $1.value.openedAt }.map(\.key) }

    /// Opens `url` in `space` through `pool`, on the engine of `source` when it copies a page. Nil when the core
    /// refuses the Space a page, as it does a locked one.
    func open(_ url: URL, in space: SpaceModel, pool: BrowserPagePool, like source: BrowserPage?) -> UUID? {
        guard
            let lease = pool.makeTransientPageLease(
                url: url, in: space, presentation: .hidden, opener: source?.corePage.id),
            let page = lease.page
        else { return nil }
        page.externalSchemeCoordinator.isAllowed = false
        // Before its document starts, so nothing in it is ever heard.
        page.runAtDocumentStart(PageMediaScript.silenceScript)
        let id = UUID()
        copies[id] = Copy(lease: lease, address: url, openedAt: .now)
        return id
    }

    func page(_ id: UUID) -> BrowserPage? { copies[id]?.lease.page }

    func address(_ id: UUID) -> URL? { copies[id]?.address }

    func spaceID(_ id: UUID) -> UUID? { copies[id]?.lease.spaceID }

    @discardableResult
    func close(_ id: UUID) -> Bool {
        guard let copy = copies.removeValue(forKey: id) else { return false }
        copy.lease.release()
        return true
    }

    func closeAll() {
        for id in ids { close(id) }
    }
}
