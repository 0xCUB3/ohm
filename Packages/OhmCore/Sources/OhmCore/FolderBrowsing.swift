import Foundation

/// What a linked device does in a Mac's folders to choose one for a chat.
public enum FolderBrowseRequest: Codable, Sendable, Equatable {
    /// Lists what is in a folder, or where to start.
    case open(path: String?)
    /// Makes a folder and lists it.
    case create(name: String, inside: String)
    /// The person chose the folder, so agents may work there.
    case choose(path: String)
}

/// A folder on a Mac and the ones in it. It never says anything of their files.
public struct FolderListing: Codable, Sendable, Equatable {
    public struct Folder: Codable, Sendable, Hashable, Identifiable {
        public let path: String
        public var id: String { path }

        public var name: String { (path as NSString).lastPathComponent }

        public init(path: String) { self.path = path }
    }

    public let path: String
    public let folders: [Folder]
    /// The Mac's other disks, told of where browsing starts.
    public let disks: [Folder]
    /// Whether agents may work in the folder itself, which they may not in all of the home folder.
    public let isChoosable: Bool

    public init(path: String, folders: [Folder] = [], disks: [Folder] = [], isChoosable: Bool = true) {
        self.path = path
        self.folders = folders
        self.disks = disks
        self.isChoosable = isChoosable
    }
}
