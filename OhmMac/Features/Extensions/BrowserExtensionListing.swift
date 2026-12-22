import SwiftUI

/// Asks for the shown Space's extensions once the window may show them, so its
/// icons are there before any page is.
struct BrowserExtensionListing: ViewModifier {
    let model: BrowserRootModel

    private var space: SpaceModel? {
        model.browser.isPrivateBrowsing || model.selectedSpaceIsLocked ? nil : model.browser.shownSpace
    }

    func body(content: Content) -> some View {
        content.task(id: space?.id) {
            if let space { model.browser.core.engines.macExtensions?.list(space) }
        }
    }
}
