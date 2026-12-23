import CoreServices
import Foundation

/// The folders of this Mac a person could mean as they type: by the way there from `~` or `/`, else by name, wherever
/// Spotlight knows one in the home folder.
public enum WorkspaceFolderSearch {
    // MARK: - Types

    public struct Folder: Sendable, Equatable {
        public let path: String
        /// Whether agents may work in it, rather than only in a folder inside.
        public let isUsable: Bool
    }

    // MARK: - Static Variables

    private static let maximumFound = 1_000
    private static let maximumShown = 30

    // MARK: - Actions

    @concurrent
    public static func folders(matching query: String) async -> [Folder] {
        let query = query.trimmingCharacters(in: .whitespaces)
        return query.hasPrefix("~") || query.hasPrefix("/") ? onTheWay(query == "~" ? "~/" : query) : named(query)
    }

    /// The folder `query` names once it ends in a slash, and those beside its last part that start with it.
    private static func onTheWay(_ query: String) -> [Folder] {
        let split = query.lastIndex(of: "/") ?? query.startIndex
        let start = String(query[query.index(after: split)...])
        let parent = (String(query[...split]) as NSString).expandingTildeInPath
        let inside = ((try? FileManager.default.contentsOfDirectory(atPath: parent)) ?? [])
            .filter { $0.hasPrefix(".") == start.hasPrefix(".") }
            .filter { start.isEmpty || $0.range(of: start, options: [.anchored, .caseInsensitive]) != nil }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { (parent as NSString).appendingPathComponent($0) }
            .filter { !OhmWorkspaceService.systemRoots.contains($0) }
            .filter { OhmWorkspaceService.isDirectory($0) && ($0 as NSString).pathExtension.isEmpty }
        let folders = ((start.isEmpty ? [parent] : []) + inside).prefix(maximumShown).map {
            Folder(path: $0, isUsable: OhmWorkspaceService.validatedWorkspaceDirectory($0) != nil)
        }
        return folders.filter { $0.isUsable || $0.path != parent }
    }

    private static func named(_ name: String) -> [Folder] {
        guard name.count > 1 else { return [] }
        let words = name.replacing(/["*\\]/) { "\\\($0.0)" }
        let text = "kMDItemContentType == \"public.folder\" && kMDItemFSName == \"*\(words)*\"cd"
        guard let search = MDQueryCreate(nil, text as CFString, nil, nil) else { return [] }
        MDQuerySetSearchScope(search, [FileManager.default.homeDirectoryForCurrentUser] as CFArray, 0)
        MDQuerySetMaxCount(search, maximumFound)
        guard MDQueryExecute(search, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [] }
        let found = (0..<MDQueryGetResultCount(search)).compactMap { index -> (rank: Int, depth: Int, path: String)? in
            guard let result = MDQueryGetResultAtIndex(search, index),
                let path = MDItemCopyAttribute(
                    Unmanaged<MDItem>.fromOpaque(result).takeUnretainedValue(), kMDItemPath) as? String
            else { return nil }
            let parts = path.split(separator: "/").map(String.init)
            guard let last = parts.last, OhmWorkspaceService.skippedDirectoryNames.isDisjoint(with: parts) else {
                return nil
            }
            let starts = last.range(of: name, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil
            return (starts ? 0 : 1, parts.count, path)
        }
        return found.sorted { ($0.rank, $0.depth, $0.path) < ($1.rank, $1.depth, $1.path) }.lazy
            .filter { OhmWorkspaceService.validatedWorkspaceDirectory($0.path) != nil }
            .prefix(maximumShown).map { Folder(path: $0.path, isUsable: true) }
    }
}
