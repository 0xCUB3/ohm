import Foundation

extension SignedInWithProvider {
    /// The read model keeps nothing: the page it names saves it with the
    /// Space's logins, which never pass through the session.
    @MainActor func apply(to state: CoreState) {}

    @MainActor func apply(to core: OhmKernel, in batch: inout CoreChangeBatch) {
        batch.providerSignIns.append(self)
    }
}
