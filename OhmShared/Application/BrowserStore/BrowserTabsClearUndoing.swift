import Foundation

// MARK: - Types

/// A clear of a Space's open tabs, or of one folder with its tabs, that the
/// core made from a window and remembers as `id`.
struct BrowserTabsClearing: Equatable {
    enum Scope: Equatable {
        case all, others
        case folder(UUID, title: String)
    }

    let id: UUID
    let space: BrowserSpaceRuntimeAssignment
    let scope: Scope

    /// What Undo and Redo call it.
    var name: LocalizedStringResource {
        switch scope {
        case .all: ShortcutCommand.clearAllTabs.title
        case .others: ShortcutCommand.clearOtherTabs.title
        case .folder: "Delete Folder and Tabs"
        }
    }
}

/// The window's own Undo for clearing a Space's tabs, which takes a
/// clear back through the core. A window without one leaves the cleared
/// tabs in the Archive.
@MainActor
protocol BrowserTabsClearUndoing: AnyObject {
    /// Offers to take back `clearing`, which the core just made from this
    /// window.
    func offerUndo(of clearing: BrowserTabsClearing)
}
