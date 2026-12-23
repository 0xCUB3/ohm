import Foundation

extension CosmeticFiltersChanged {
    @MainActor func apply(to state: CoreState) {
        state.cosmeticFilterRevision += 1
    }
}
