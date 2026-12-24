import Foundation

extension SpaceLockChanged {
    /// A Space that holds no grant and waits on nobody leaves the map.
    @MainActor func apply(to state: CoreState) {
        var access = state.spaceAccessStorage
        access[spaceID] = isUnlocked || isAuthenticating ? self : nil
        state.publish(access, into: \.spaceAccessStorage, as: \.spaceAccess)
    }

    @MainActor func apply(to core: OhmKernel, in batch: inout CoreChangeBatch) {
        batch.notificationAccessChanged = true
        apply(to: core.state)
    }
}
