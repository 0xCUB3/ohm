import Foundation

extension CloseReady {
    /// A close preparation's end and its question about downloads in progress
    /// change no model: `OhmKernel.prepareToClose` hears the end, and the
    /// question's presenter follows prompts.
    @MainActor func apply(to state: CoreState) {}

    @MainActor func apply(to core: OhmKernel, in batch: inout CoreChangeBatch) {
        apply(to: core.state)
        batch.closesReady.append(self)
    }
}

extension ClosePageAsked {
    /// A close that starts waiting on a page's question changes no model:
    /// the Apple apps present that question from the prompt itself. It sits
    /// beside the preparation's end, so the Xcode project needs no new file.
    @MainActor func apply(to state: CoreState) {}
}
