import Foundation

/// The folder last used in each Space on this Mac, where its next new chat starts. It never syncs.
@MainActor
final class AskLastFolders {
    // MARK: - Types

    private struct Folder: Codable, Sendable {
        let path: String
    }

    // MARK: - Static Variables

    static let shared = AskLastFolders()

    // MARK: - Variables

    private var folders: [UUID: Folder]
    private let archive: OhmLocalArchive<[UUID: Folder]>

    subscript(spaceID: UUID?) -> String? {
        get { spaceID.flatMap { folders[$0]?.path } }
        set {
            guard let spaceID, folders[spaceID]?.path != newValue else { return }
            folders[spaceID] = newValue.map(Folder.init)
            archive.write(folders)
        }
    }

    // MARK: - Initializers

    init(file: URL = OhmLocalArchive<[UUID: Folder]>("Ask", "space-folders.json").url) {
        archive = OhmLocalArchive(url: file)
        folders = archive.read() ?? [:]
    }
}
