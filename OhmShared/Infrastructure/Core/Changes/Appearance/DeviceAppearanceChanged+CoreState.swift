import Foundation

extension DeviceAppearanceChanged {
    @MainActor func apply(to state: CoreState) {
        state.deviceAppearance = appearance
    }

    @MainActor func apply(to core: OhmKernel, in batch: inout CoreChangeBatch) {
        apply(to: core.state)
        batch.deviceAppearance = appearance
    }
}
