import Foundation

extension BrowserPagePool {
    // MARK: - Types

    /// Identifies the exact card set and active selection currently presented by a window.
    struct PresentationKey: Equatable {
        let windowID: UUID
        let spaceID: UUID
        let profileID: UUID
        let cardIDs: [UUID]
        let activeTabID: UUID
    }

    // MARK: - Actions - Presentation

    func select(at time: Date = .now) {
        startInitialNavigations(presentCards(tab: browser.shownTab, space: browser.shownSpace, at: time))
    }

    func invalidatePresentation() {
        lastPresentationKey = nil
    }

    func isPresentationCurrent(
        _ key: PresentationKey, members: [TabStateModel], space: SpaceModel
    ) -> Bool {
        guard lastPresentationKey == key,
            activeTabID == key.activeTabID,
            presentedTabIDs == key.cardIDs
        else { return false }
        return members.allSatisfy { member in
            guard !hasPendingNavigation(for: member.id) else { return false }
            guard member.nativeContent == nil else { return true }
            let assignment = BrowserTabRuntimeAssignment(
                tabID: member.id, spaceID: space.id, profileID: space.profileID)
            if let page = host.page(matching: assignment) {
                if member.url.flatMap(URL.init(address:)) != nil,
                    !page.isAwaitingPopupNavigation,
                    page.pageEngine.currentURL == nil,
                    page.navigationReporter?.pendingURL == nil,
                    page.live.pendingURL == nil
                {
                    return false
                }
                return true
            }
            return hasMatchingOpening(for: member, assignment: assignment)
        }
    }
}
