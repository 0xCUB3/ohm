import Foundation

extension PageRehosted {
    /// The `PageChanged` before it carries the page on its new engine; its
    /// followers hear of the move through `OhmKernel.followRehostedPages`.
    @MainActor func apply(to state: CoreState) {}

    @MainActor func apply(to core: OhmKernel, in batch: inout CoreChangeBatch) {
        apply(to: core.state)
        batch.rehostedPages.append(self)
    }
}

extension ProtectedMediaUnplayable {
    /// The Apple apps always have an engine that plays protected media, so a
    /// page moves there (`PageRehosted`) and this never arrives; the read
    /// model keeps nothing. It sits beside the move it stands in for, so the
    /// Xcode project needs no new file.
    @MainActor func apply(to state: CoreState) {}
}
