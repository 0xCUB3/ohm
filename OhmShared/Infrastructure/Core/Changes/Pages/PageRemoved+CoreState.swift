import Foundation

extension PageRemoved {
    @MainActor func apply(to state: CoreState) {
        let removed = state.pagesStorage[pageID]
        state.publish(nil, forKey: pageID, into: \.pagesStorage, as: \.pages)
        state.pageBlocking[pageID] = nil
        if let removed { state.indexPageRemoved(removed) }
    }
}
