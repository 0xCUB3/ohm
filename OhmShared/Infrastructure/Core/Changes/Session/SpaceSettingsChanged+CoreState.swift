import Foundation

extension SharedPinsChanged {
    // Apple sidebars observe the source Space through SpaceModel.pinSource.
    @MainActor func apply(to state: CoreState) {}
}

extension SpaceSettingsChanged {
    @MainActor func apply(to state: CoreState) {
        state.space(spaceID, in: workspaceID)?.apply(self)
        state.touch(workspaceID)
    }

    @MainActor func apply(to core: OhmKernel, in batch: inout CoreChangeBatch) {
        batch.notificationAccessChanged = true
        apply(to: core.state)
    }
}
