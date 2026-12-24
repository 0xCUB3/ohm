import Foundation

extension PlatformSettingsArrived {
    /// Another device set these, which the app keeps in its defaults.
    @MainActor func apply(to state: CoreState) {}

    @MainActor func apply(to core: OhmKernel, in batch: inout CoreChangeBatch) {
        core.platformSettingsHandler?(values)
    }
}
