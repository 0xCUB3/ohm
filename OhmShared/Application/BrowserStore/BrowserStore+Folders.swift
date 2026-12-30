import Foundation

extension BrowserStore {
    @discardableResult
    func fileTabs(
        _ tabs: [UUID], matching assignment: BrowserSpaceRuntimeAssignment,
        into folderID: UUID?, location: BrowserFolderLocation, before anchor: UUID? = nil,
        beforeFolderID: UUID? = nil, detachesSplitMembers: Bool = false
    ) -> Bool {
        guard spaceModel(matching: assignment) != nil else { return false }
        return family.send(
            FileTabs(
                workspaceID: family.workspaceID, windowID: windowID, spaceID: assignment.spaceID,
                selection: TabSelection(tabIDs: tabs, folderIDs: [], memberTabIDs: tabs),
                placement: location.tabPlacement, folderID: folderID, beforeTabID: anchor,
                beforeFolderID: beforeFolderID, leavesSplits: detachesSplitMembers),
            from: self)
    }
}
