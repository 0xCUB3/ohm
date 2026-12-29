import Foundation

/// What a folder tells the agents that work in it: the user's global agent rules, the folder's CLAUDE.md, AGENTS.md and
/// rules, those of the folders above it, and every file they import. Each agent's CLI reads only some of these, and
/// drops some without a word, so Ohm reads them for all of them and turns the CLI's own reading of them off.
public struct FolderInstructions: Sendable, Equatable {
    // MARK: - Types

    private struct File: Sendable, Equatable {
        let path: String
        let text: String
    }

    // MARK: - Static Variables

    /// User-global instruction files read before the folder chain so project rules can specialize them.
    private static let globalRuleFiles = [
        ".agents/AGENTS.md",
        ".claude/CLAUDE.md",
        ".gemini/GEMINI.md",
        ".codex/AGENTS.md",
    ]
    /// How far Claude Code follows an import within an import.
    private static let maximumDepth = 4
    private static let maximumBytes = 256 * 1024
    /// Code, whose imports are only examples, and comments, which are for people.
    private static let codeOrComment = try! NSRegularExpression(
        pattern: #"(?m)^[ \t]*(`{3,}|~{3,})[^\n]*\n(?:[\s\S]*?\n)??[ \t]*\1[`~]*[ \t]*$|^[ \t]*(?:```|~~~)[\s\S]*\z"#
            + #"|(`+)(?!`)(?:(?!\n[ \t]*\n)[\s\S])+?(?<!`)\2(?!`)|<!--[\s\S]*?-->"#)
    private static let importMark = try! NSRegularExpression(pattern: #"(?:^|\s)@((?:\\ |[^\s\\])+)"#)

    // MARK: - Variables

    public let folder: String
    /// The files among them that a CLI could find by itself.
    private(set) var ruleFiles: [String] = []
    /// Files that no agent is given, since they may hold secrets, aren't text or are too long.
    public private(set) var leftOut: [String] = []
    private var files: [File] = []
    private var seen: Set<String> = []
    private var room = maximumBytes

    public var isEmpty: Bool { files.isEmpty }

    /// Every file with its path, the folder's own last, or nil when there is none.
    var text: String? {
        files.isEmpty ? nil : files.map { "Contents of \($0.path):\n\n\($0.text)" }.joined(separator: "\n\n")
    }

    // MARK: - Actions - Paths

    /// Whether `url` resolves to `home`, which is never treated as a chosen project folder.
    public static func isHomeDirectory(
        _ url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Bool {
        let target = OhmWorkspaceService.canonicalPath(url.path) ?? url.path
        let resolvedHome = OhmWorkspaceService.canonicalPath(home.path) ?? home.path
        return target == resolvedHome
    }

    // MARK: - Initializers

    public init(of folder: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.folder = OhmWorkspaceService.canonicalPath(folder.path) ?? folder.path
        let home = OhmWorkspaceService.canonicalPath(home.path) ?? home.path
        guard self.folder != home else { return }
        let homeFolder = home as NSString
        for name in Self.globalRuleFiles {
            _ = take(homeFolder.appendingPathComponent(name))
        }
        var places = [self.folder]
        while let parent = places.last.map({ ($0 as NSString).deletingLastPathComponent }),
            parent != places.last, parent != home, places.last != home
        {
            places.append(parent)
        }
        for place in places.reversed() {
            let place = place as NSString
            // The home folder's `.claude` is loaded above with the other user-global files.
            let own = place as String == home ? [] : [".claude/CLAUDE.md"] + Self.rules(in: place)
            let override = "AGENTS.override.md"
            let isOverridden = FileManager.default.fileExists(atPath: place.appendingPathComponent(override))
            for name in ["CLAUDE.md"] + own + ["CLAUDE.local.md", isOverridden ? override : "AGENTS.md"] {
                let path = place.appendingPathComponent(name)
                if take(path), leftOut.last != path { ruleFiles.append(path) }
            }
        }
    }

    // MARK: - Actions - Changes

    /// What an agent that was told `earlier` needs to hear, or nil when that is nothing: only the lines that changed. A
    /// folder may keep notes among its rules that agents write in all the time.
    func changes(since earlier: FolderInstructions) -> String? {
        let known = Dictionary(earlier.files.map { ($0.path, $0.text) }, uniquingKeysWith: { first, _ in first })
        let kept = Set(files.map(\.path))
        var news = files.compactMap { file -> String? in
            guard let old = known[file.path] else { return "Contents of \(file.path), which is new:\n\n\(file.text)" }
            guard old != file.text else { return nil }
            let lines = file.text.split(separator: "\n", omittingEmptySubsequences: false)
            let edits = lines.difference(from: old.split(separator: "\n", omittingEmptySubsequences: false)).map {
                switch $0 {
                case .remove(_, let line, _): "- \(line)"
                case .insert(_, let line, _): "+ \(line)"
                }
            }.joined(separator: "\n")
            return edits.utf8.count < file.text.utf8.count
                ? "Lines taken out (-) and put in (+) in \(file.path):\n\(edits)"
                : "Contents of \(file.path) now:\n\n\(file.text)"
        }
        news += earlier.files.filter { !kept.contains($0.path) }.map { "\($0.path) no longer applies." }
        guard !news.isEmpty else { return nil }
        return "The folder's instructions changed. Follow them as they are now.\n\n" + news.joined(separator: "\n\n")
    }

    // MARK: - Actions - Reading

    private static func rules(in place: NSString) -> [String] {
        let folder = place.appendingPathComponent(".claude/rules")
        let all = FileManager.default.enumerator(atPath: folder)?.compactMap { $0 as? String } ?? []
        return all.filter { $0.hasSuffix(".md") }.sorted().map { ".claude/rules/\($0)" }
    }

    /// Reads the file at `path` once, then what it imports. Answers whether there is one.
    private mutating func take(_ path: String, depth: Int = 0) -> Bool {
        guard let real = OhmWorkspaceService.canonicalPath(path),
            let values = try? URL(filePath: real).resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
            values.isRegularFile == true
        else { return false }
        guard seen.insert(real).inserted else { return true }
        let path = depth == 0 ? path : real
        guard !OhmWorkspaceService.holdsSecrets(real), values.fileSize ?? .max <= room,
            let raw = try? String(contentsOfFile: real, encoding: .utf8), !raw.contains("\0")
        else {
            leftOut.append(path)
            return true
        }
        room -= raw.utf8.count
        let place = files.count
        var (text, imports) = Self.parse(raw)
        for name in imports where depth < Self.maximumDepth && follow(name, from: [path, real], depth: depth + 1) {
            // In a message, an agent's CLI would take the mark as one to attach the file by.
            text = text.replacing("@\(name)", with: name)
        }
        // A folder may keep the same rules under both names.
        if !text.isEmpty, !files.contains(where: { $0.text == text }) {
            files.insert(File(path: path, text: text), at: place)
        }
        return true
    }

    /// Reads the file an import names, as seen from either place the file that names it is at. Answers whether there is
    /// one.
    private mutating func follow(_ name: String, from files: [String], depth: Int) -> Bool {
        var name = String(name.replacing("\\ ", with: " ").prefix { $0 != "#" })
        while !name.isEmpty {
            let places = files.map { ($0 as NSString).deletingLastPathComponent }
            let paths =
                name.hasPrefix("/") || name.hasPrefix("~/")
                ? [(name as NSString).expandingTildeInPath] : places.map { "\($0)/\(name)" }
            if paths.contains(where: { take($0, depth: depth) }) { return true }
            // The end of a sentence isn't part of the name.
            guard let last = name.last, ".,;:!?)]}'\"".contains(last) else { return false }
            name.removeLast()
        }
        return false
    }

    /// `raw` without its comments, and the paths it imports, as it writes them.
    private static func parse(_ raw: String) -> (text: String, imports: [String]) {
        let shown = NSMutableString(string: raw)
        let scanned = NSMutableString(string: raw)
        for match in codeOrComment.matches(in: raw, range: NSRange(location: 0, length: shown.length)).reversed() {
            if shown.substring(with: match.range).hasPrefix("<!--") { shown.deleteCharacters(in: match.range) }
            scanned.replaceCharacters(in: match.range, with: "`")
        }
        let imports = importMark.matches(in: scanned as String, range: NSRange(location: 0, length: scanned.length))
            .map { scanned.substring(with: $0.range(at: 1)) }
        return ((shown as String).trimmingCharacters(in: .whitespacesAndNewlines), imports)
    }
}
