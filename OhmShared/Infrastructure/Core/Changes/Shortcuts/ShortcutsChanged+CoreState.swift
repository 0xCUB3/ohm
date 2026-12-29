import Foundation

extension ShortcutsChanged {
    /// The core publishes every offered command's binding at once.
    @MainActor func apply(to state: CoreState) {
        state.setShortcuts(bindings: bindings, isCustomized: isCustomized)
    }
}
