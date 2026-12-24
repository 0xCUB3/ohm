import Foundation

/// The files a turn made on this Mac: those its agent wrote, or names in its reply, that came to be while it ran.
struct BrowserAskMadeFiles: Equatable, Sendable {
    // MARK: - Static Variables

    /// Reads further than this many names and a reply is a listing.
    private static let maximumNames = 40

    // MARK: - Variables

    let urls: [URL]

    // MARK: - Initializers

    /// Looks for what `turn` made. A name that isn't a whole path is one in `workspacePath`.
    init(of turn: BrowserAskTurn, workspacePath: String?) {
        let folder = workspacePath.map { URL(filePath: $0, directoryHint: .isDirectory) }
        let written = turn.steps.filter { $0.kind == .edit && $0.isFinished && !$0.isError }.compactMap(\.detail)
        let named = Self.names(in: turn.reply).prefix(Self.maximumNames)
        var seen = Set<String>()
        urls = (written + named).compactMap { name -> URL? in
            let path = (name as NSString).expandingTildeInPath
            guard let url = path.hasPrefix("/") ? URL(filePath: path) : folder?.appending(path: path) else {
                return nil
            }
            let file = url.standardizedFileURL.resolvingSymlinksInPath()
            guard seen.insert(file.path).inserted, !file.lastPathComponent.hasPrefix("."),
                let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .creationDateKey]),
                values.isRegularFile == true, let made = values.creationDate, made >= turn.startedAt
            else { return nil }
            return file
        }
    }

    /// What `text` writes as code or links to that could be a file: the last part has an extension.
    private static func names(in text: String) -> [String] {
        let quoted = text.matches(of: /`([^`\n]{3,300})`/).map { String($0.output.1) }
        let linked = text.matches(of: /\]\((?:file:\/\/)?([^)\s]{3,300})\)/).map {
            String($0.output.1).removingPercentEncoding ?? String($0.output.1)
        }
        return (quoted + linked).filter { name in
            !name.contains("://") && !(name as NSString).pathExtension.isEmpty
        }
    }
}
