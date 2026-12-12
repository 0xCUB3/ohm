import SwiftUI
import UIKit

extension MobileBrowserCommandContext {
    /// The on-screen direction resolved against this shell's layout, so the
    /// hardware-keyboard menu and the launcher ask the same question.
    func canMoveFocusedSplitCard(
        _ direction: BrowserSplitCardMoveDirection
    ) -> Bool {
        canMoveFocusedSplitCard(
            direction.memberOffset(layoutDirection: layoutDirection)
        )
    }

    func moveFocusedSplitCard(_ direction: BrowserSplitCardMoveDirection) {
        moveFocusedSplitCard(
            direction.memberOffset(layoutDirection: layoutDirection)
        )
    }

    /// Toggles content blocking for the page the window shows, which finishes
    /// on its own once the engine applies it.
    @MainActor
    func beginTogglingContentBlocking() {
        Task { await toggleContentBlocking() }
    }

    /// Clears what the active page's site keeps in `category`, without
    /// waiting for it.
    @MainActor
    func beginClearingSiteData(_ category: BrowsingDataCategory) {
        Task { await clearSiteData(category) }
    }

    /// Runs `command` as the platform does, when it has an answer for it and
    /// can run it now.
    @MainActor
    private func performFromPalette(_ command: ShortcutCommand) -> Bool {
        guard isOffered(command), let action = MobileBrowserCommand.of(command), action.isAvailable(self) else {
            return false
        }
        action.run(self)
        return true
    }
}
