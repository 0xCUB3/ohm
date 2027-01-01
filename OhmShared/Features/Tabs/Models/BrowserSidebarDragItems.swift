import CoreTransferable
import Foundation
import UniformTypeIdentifiers

struct BrowserTabDragItem: Codable, Equatable, Transferable, Sendable {
    let tabID: UUID
    let spaceID: UUID
    let profileID: UUID
    /// The window it is dragged from, where there can be another to drop it in.
    var windowID: UUID?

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
}
