import Foundation

extension SessionInitialized {
    /// The read model keeps nothing of session initialization.
    @MainActor func apply(to state: CoreState) {}
}
