import Foundation

/// The actions a window takes on the tabs and folders its sidebar selected.
/// Each is one intent whose rules the core owns: a menu asks `canSend` before
/// it offers one, and `send` shows the window what the core did.
extension BrowserStore {
    // MARK: - Actions - Batches

    /// Archives the selected open tabs.
    func closing(_ request: BrowserCapturedSelection) -> BrowserTabBatch {
        BrowserTabBatch(
            CloseTabs(
                workspaceID: family.workspaceID, windowID: windowID, spaceID: request.spaceID,
                selection: request.selection),
            reselection: .cleared, closesPages: true)
    }

    /// Deletes the selected tabs, saved and pinned ones included.
    func deleting(_ request: BrowserCapturedSelection) -> BrowserTabBatch {
        BrowserTabBatch(
            DeleteTabs(
                workspaceID: family.workspaceID, windowID: windowID, spaceID: request.spaceID,
                selection: request.selection),
            reselection: .cleared, closesPages: true)
    }

    /// Copies the selected tabs to the end of the open tabs.
    func duplicating(_ request: BrowserCapturedSelection) -> BrowserTabBatch {
        BrowserTabBatch(
            DuplicateTabs(
                workspaceID: family.workspaceID, windowID: windowID, spaceID: request.spaceID,
                selection: request.selection),
            reselection: .copies)
    }

    /// Moves the selected tabs to another Space, which the core has the
    /// window follow them to when the person's link preferences say so.
    func moving(_ request: BrowserCapturedSelection, to destination: BrowserSpaceRuntimeAssignment) -> BrowserTabBatch {
        BrowserTabBatch(
            MoveTabsToSpace(
                workspaceID: family.workspaceID, windowID: windowID, spaceID: request.spaceID,
                selection: request.selection,
                destinationSpaceID: destination.spaceID),
            reselection: .cleared, destination: destination)
    }

    // MARK: - Actions - Sending

    /// Whether the core would accept the action now.
    func canSend(_ batch: BrowserTabBatch) -> Bool { family.canSend(batch.intent, from: self) }

    /// The rule that would refuse the action now, or nil when the core would take it.
    func refusal(of batch: BrowserTabBatch) -> Rejection? { family.refusal(of: batch.intent, from: self) }

    /// Sends the action, and then prepares the pages of the copies it made,
    /// selects what the action leaves selected, and remembers the tab the
    /// window follows to another Space. Throws the rule that refused it.
    func send(_ batch: BrowserTabBatch, for request: BrowserCapturedSelection) throws(Rejection) {
        let sources = spaceModel(matching: request.assignment).map(BrowserTabCopySources.init)
        let changes = try family.commit(batch.intent, from: self)
        let copies = changes.compactMap(\.tabCopied).filter { $0.workspaceID == family.workspaceID }
        if let sources { prepareAcceptedCopies(copies, from: sources) }
        // The window followed the tabs when the core moved it to their Space.
        pendingMovedTabActivation = batch.destination.flatMap { destination in
            guard selectedSpaceID == destination.spaceID else { return nil }
            return selectedTabID(in: destination.spaceID).map {
                BrowserTabRuntimeAssignment(tabID: $0, spaceID: destination.spaceID, profileID: destination.profileID)
            }
        }
        batch.reselection.apply(tabMultiSelection, copies, request)
    }
}
