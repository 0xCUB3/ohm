import Foundation
import Observation
import OhmCore

/// The folder and note each Space has on this device, kept beside its chats, which hold their own folder. They never
/// sync. Whoever reads one checks first that its Space is unlocked.
@Observable
@MainActor
final class BrowserSpaceFolders {
    // MARK: - Static Variables

    static let shared = BrowserSpaceFolders()

    // MARK: - Variables

    private var folders: [UUID: SpaceFolder]
    @ObservationIgnored private let archive: OhmLocalArchive<[UUID: SpaceFolder]>

    subscript(spaceID: UUID?) -> SpaceFolder? {
        get { spaceID.flatMap { folders[$0] } }
        set {
            guard let spaceID, folders[spaceID] != newValue else { return }
            folders[spaceID] = newValue
            archive.write(folders)
        }
    }

    // MARK: - Initializers

    init(archive: OhmLocalArchive<[UUID: SpaceFolder]> = OhmLocalArchive("Ask", "space-folders.json")) {
        self.archive = archive
        folders = archive.read() ?? [:]
    }
}
