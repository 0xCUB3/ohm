import Foundation

extension PageBlockingChanged {
    @MainActor func apply(to state: CoreState) {
        state.pageBlocking[pageID] = blocking
    }
}
