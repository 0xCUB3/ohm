import Foundation

/// The files of a chat's folder, as a message names them.
public actor WorkspaceFileSearch {
    // MARK: - Static Variables

    public static let shared = WorkspaceFileSearch()
    private static let maxEntries = 50_000
    /// How long a list of a folder's files stays good, which spares most keys a walk through it.
    private static let life: Duration = .seconds(10)

    // MARK: - Variables

    private var listed: (folder: String, files: [String], at: ContinuousClock.Instant)?

    // MARK: - Actions

    /// Paths in `folder` that `query` could mean, best first: by the file's name, then by the way there. The ones
    /// nearest the top come first.
    public func files(matching query: String, in folder: String, limit: Int = 50) -> [String] {
        let ranked = files(in: folder).compactMap { path -> (rank: Int, depth: Int, path: String)? in
            let name = path[(path.lastIndex(of: "/").map(path.index(after:)) ?? path.startIndex)...]
            let depth = path.utf8.count { $0 == UInt8(ascii: "/") }
            if query.isEmpty || name.range(of: query, options: [.anchored, .caseInsensitive]) != nil {
                return (0, depth, path)
            }
            if name.range(of: query, options: .caseInsensitive) != nil { return (1, depth, path) }
            return path.range(of: query, options: .caseInsensitive).map { _ in (2, depth, path) }
        }
        return ranked.sorted { ($0.rank, $0.depth, $0.path) < ($1.rank, $1.depth, $1.path) }.prefix(limit).map(\.path)
    }

    private func files(in folder: String) -> [String] {
        let now = ContinuousClock.now
        if let listed, listed.folder == folder, now - listed.at < Self.life { return listed.files }
        let files = Self.walk(folder)
        listed = (folder, files, now)
        return files
    }

    /// Every file in `folder` but hidden ones, and what a build or a package manager put there.
    private static func walk(_ folder: String) -> [String] {
        guard OhmWorkspaceService.isDirectory(folder),
            let entries = FileManager.default.enumerator(
                at: URL(fileURLWithPath: folder, isDirectory: true), includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants, .producesRelativePathURLs])
        else { return [] }
        var files: [String] = []
        for case let entry as URL in entries.lazy.prefix(maxEntries) {
            if OhmWorkspaceService.skippedDirectoryNames.contains(entry.lastPathComponent) {
                entries.skipDescendants()
            } else if (try? entry.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                files.append(entry.relativePath)
            }
        }
        return files
    }
}
