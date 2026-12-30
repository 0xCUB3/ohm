import Foundation

@testable import Ohm

extension BrowserStore {
    func seedTabTitle(_ title: String, for id: UUID, in spaceID: UUID) throws {
        try family.commit(
            RenameTab(workspaceID: family.workspaceID, spaceID: spaceID, tabID: id, title: title),
            from: self)
    }

    func seedTabFavicon(_ image: Data, for id: UUID, in spaceID: UUID) throws {
        try family.commit(
            ChooseTabIcon(
                workspaceID: family.workspaceID, spaceID: spaceID, tabID: id, mode: .pulled, emoji: nil, accent: nil),
            from: self, offering: image)
    }
}
