import Foundation

extension PageOpened {
    @MainActor func apply(to state: CoreState) {
        let model = PageStateModel(page)
        state.publish(model, forKey: page.id, into: \.pagesStorage, as: \.pages)
        state.indexPageOpened(model)
    }
}
