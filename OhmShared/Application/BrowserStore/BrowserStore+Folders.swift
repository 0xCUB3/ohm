import Foundation

extension BrowserStore {
    @discardableResult
    func createTabFolder(
        _ tabs: [UUID], in spaceID: UUID, detachesSplitMembers: Bool = false, isGroup: Bool = false
    ) -> UUID? {
        guard !isDeleting(spaceID),
            let id = createSessionTabFolder(
                tabs, in: spaceID, detachesSplitMembers: detachesSplitMembers, isGroup: isGroup)
        else { return nil }
        return id
    }

    @discardableResult
    func fileTabs(
        _ tabs: [UUID], matching assignment: BrowserSpaceRuntimeAssignment,
        into folderID: UUID?, location: BrowserFolderLocation, before anchor: UUID? = nil,
        beforeFolderID: UUID? = nil, detachesSplitMembers: Bool = false
    ) -> Bool {
        guard spaceModel(matching: assignment) != nil,
            fileSessionTabs(
                tabs, in: assignment.spaceID, into: folderID, location: location, before: anchor,
                beforeFolderID: beforeFolderID, detachesSplitMembers: detachesSplitMembers)
        else { return false }
        return true
    }
}
