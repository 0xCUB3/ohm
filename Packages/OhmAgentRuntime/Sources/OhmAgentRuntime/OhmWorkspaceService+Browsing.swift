import Foundation
import OhmCore

/// Lets a linked device look through this Mac's folders for one its chat is to work in.
extension OhmWorkspaceService {
    // MARK: - Actions

    /// Does what `request` asks, or answers nil when the folder is not one to show or can't be made.
    public func browse(_ request: FolderBrowseRequest) -> FolderListing? {
        switch request {
        case .open(let path):
            return listing(of: path)
        case .create(let name, let parent):
            guard let name = try? Self.sanitizedFolderName(name),
                let parent = listed(parent, under: [homePath] + Self.disks)
            else { return nil }
            let path = parent + "/" + name
            // An existing folder of that name is left as it is.
            guard mkdir(path, 0o755) == 0 else { return nil }
            return listing(of: path)
        case .choose(let path):
            return approveUserSelectedFolder(path).map { FolderListing(path: $0) }
        }
    }

    /// `raw` with its links followed, when it is a folder a device may look in: one of the person's own under `roots`,
    /// which are the home folder and other disks.
    private func listed(_ raw: String, under roots: [String]) -> String? {
        guard !raw.contains("\0"), let path = Self.canonicalPath(raw), Self.isDirectory(path),
            roots.contains(where: { Self.isInside(path, root: $0) }),
            !Self.isInside(path, root: homePath + "/Library"), !Self.holdsSecrets(path),
            !path.split(separator: "/").contains(where: { $0.hasPrefix(".") })
        else { return nil }
        return path
    }

    private func listing(of raw: String?) -> FolderListing? {
        let disks = Self.disks
        let roots = [homePath] + disks
        guard let path = listed(raw ?? homePath, under: roots),
            let children = try? FileManager.default.contentsOfDirectory(
                at: URL(filePath: path, directoryHint: .isDirectory),
                includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles])
        else { return nil }
        let libraryRoot = homePath + "/Library"
        var folders: [FolderListing.Folder] = []
        folders.reserveCapacity(children.count)
        for child in children {
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]
            guard let values = try? child.resourceValues(forKeys: keys),
                values.isPackage != true
            else { continue }
            let childPath = child.path(percentEncoded: false)
            if values.isSymbolicLink == true {
                guard listed(childPath, under: roots) != nil else { continue }
            } else {
                guard values.isDirectory == true,
                    !Self.isInside(childPath, root: libraryRoot),
                    !Self.holdsSecrets(childPath)
                else { continue }
            }
            folders.append(FolderListing.Folder(path: childPath))
        }
        return FolderListing(
            path: path, folders: folders.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
            disks: raw == nil ? disks.map { FolderListing.Folder(path: $0) } : [],
            isChoosable: (try? validateAllowedPath(canonicalPath: path, raw: path)) != nil)
    }

    /// The disks other than the one macOS starts from.
    private static var disks: [String] {
        (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: .skipHiddenVolumes) ?? [])
            .map(\.path).filter { isInside($0, root: "/Volumes") }
    }
}
