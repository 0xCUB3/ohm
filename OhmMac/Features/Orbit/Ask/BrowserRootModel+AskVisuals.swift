import Foundation

extension BrowserRootModel {
    // MARK: - Actions

    /// Opens `file`, a visual saved as a page, in a tab of the shown Space.
    func openAskVisual(_ file: URL) {
        guard ExternalLocalDocument.accepts(file), !selectedSpaceIsLocked, let space = browser.shownSpace,
            browser.openNewTab(url: file, matching: BrowserSpaceRuntimeAssignment(space: space)) != nil
        else { return }
        pages.select()
        pages.load(file)
    }
}
