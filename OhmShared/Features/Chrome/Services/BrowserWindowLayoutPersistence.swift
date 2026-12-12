import CoreGraphics
import Foundation

@MainActor
struct BrowserWindowLayoutPersistence {
    let windowState: BrowserWindowStateStore?

    func restoreSidebarWidth(_ width: CGFloat, transaction: inout BrowserSidebarWidthTransaction) {
        guard windowState == nil, width != transaction.persistedWidth else { return }
        transaction.restore(persistedWidth: width)
    }

    /// Returns the committed width so it also becomes the width new windows
    /// open with. A window with its own store keeps the width as well, so
    /// reopening that window restores what it had.
    func commitSidebarWidth(_ width: CGFloat, transaction: inout BrowserSidebarWidthTransaction) -> CGFloat? {
        transaction.resize(to: width)
        guard let committedWidth = transaction.commit() else { return nil }
        windowState?.captureSidebar(width: Double(committedWidth))
        return committedWidth
    }

    func commitSplitLayout(_ resize: BrowserSplitWidthTransaction.Resize) {
        guard let windowState, let groupID = resize.groupID else { return }
        windowState.captureSplitLayout(
            fractions: resize.fractions, for: groupID, expectedMembers: resize.expectedMembers)
    }
}
