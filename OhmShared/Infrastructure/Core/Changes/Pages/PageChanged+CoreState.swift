import Foundation

extension PageChanged {
    /// A page that stays open keeps its object, which notifies only for what
    /// really changed. The core publishes a page's `PageOpened` before any
    /// change to it, so a change for a page the state does not hold is about
    /// one already removed and changes nothing.
    @MainActor func apply(to state: CoreState) {
        guard let existing = state.pagesStorage[self.page.id] else { return }
        let oldTabID = existing.tabID
        let oldPhase = existing.phase
        if existing.live.failure == nil, let failure = self.page.live.failure {
            ProblemReportRecorder.shared.record(
                .pageFailed(failure.error, code: failure.code), in: self.page.spaceID, of: self.page.workspaceID,
                state: state)
        }
        existing.update(self.page)
        state.indexPageChanged(
            pageID: self.page.id, from: oldTabID, to: self.page.tabID, phaseChanged: oldPhase != self.page.phase)
    }

    @MainActor func apply(to core: OhmKernel, in batch: inout CoreChangeBatch) {
        // Read before the change lands: whether it moves the page to another engine.
        if let before = core.state.pages[page.id]?.engine, before != page.engine {
            batch.movedPages.append(page.id)
        }
        apply(to: core.state)
    }
}
