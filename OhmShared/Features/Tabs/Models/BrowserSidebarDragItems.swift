import CoreTransferable
import Foundation
import UniformTypeIdentifiers

struct BrowserFolderDragItem: Codable, Equatable, Transferable, Sendable {
    let folderID: UUID
    let spaceID: UUID
    let profileID: UUID
    /// Snapshot of the whole subtree; detects membership changes during a lift.
    var memberTabIDs: [UUID]? = nil
    var selection: BrowserCapturedSelection? = nil

    var spaceAssignment: BrowserSpaceRuntimeAssignment {
        BrowserSpaceRuntimeAssignment(
            spaceID: spaceID,
            profileID: profileID
        )
    }

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .json)
    }

    /// The selection a lift captures stays with the lift; the payload names
    /// only the folder.
    private enum CodingKeys: String, CodingKey {
        case folderID, spaceID, profileID, memberTabIDs
    }
}

struct BrowserTabDragItem: Codable, Equatable, Transferable, Sendable {
    let tabID: UUID
    let spaceID: UUID
    let profileID: UUID
    var selection: BrowserCapturedSelection? = nil

    var runtimeAssignment: BrowserTabRuntimeAssignment {
        BrowserTabRuntimeAssignment(
            tabID: tabID,
            spaceID: spaceID,
            profileID: profileID
        )
    }

    var spaceAssignment: BrowserSpaceRuntimeAssignment {
        BrowserSpaceRuntimeAssignment(
            spaceID: spaceID,
            profileID: profileID
        )
    }

    static var transferRepresentation: some TransferRepresentation {
        // This payload never leaves Ohm. JSON avoids advertising a document
        // type for an internal sidebar-reordering gesture.
        CodableRepresentation(contentType: .json)
    }

    /// The selection a lift captures stays with the lift; the payload names
    /// only the tab.
    private enum CodingKeys: String, CodingKey {
        case tabID, spaceID, profileID
    }
}
