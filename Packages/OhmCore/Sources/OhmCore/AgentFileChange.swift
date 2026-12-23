import Foundation

/// One file an agent changed, as the lines it took out and put in.
public struct AgentFileChange: Codable, Hashable, Sendable {
    // MARK: - Static Variables

    /// How many unchanged lines show around a change.
    private static let context = 3

    // MARK: - Types

    public enum Kind: String, Codable, Hashable, Sendable { case added, changed, deleted }

    /// One line of the change, with its number before and after.
    public struct Line: Hashable, Sendable {
        public enum Kind: Hashable, Sendable { case same, added, removed, gap }

        public let kind: Kind
        public let text: String
        public var old: Int?
        public var new: Int?
    }

    // MARK: - Variables

    public let path: String
    public let kind: Kind
    /// The changed lines with a few around them, as `diff -u` writes them below its file names.
    public let patch: String
    public let additions: Int
    public let deletions: Int

    /// The lines to show, with a gap between parts of the file that aren't next to each other.
    public var lines: [Line] {
        var lines: [Line] = []
        var old: Int?
        var new: Int?
        for raw in patch.split(separator: "\n", omittingEmptySubsequences: false) {
            if let part = raw.wholeMatch(of: /@@(?: -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)?)? @@.*/) {
                (old, new) = (part.1.flatMap { Int($0) }, part.2.flatMap { Int($0) })
                if !lines.isEmpty { lines.append(Line(kind: .gap, text: "")) }
                continue
            }
            let text = String(raw.dropFirst())
            switch raw.first {
            case "+":
                lines.append(Line(kind: .added, text: text, new: new))
                new = new.map { $0 + 1 }
            case "-":
                lines.append(Line(kind: .removed, text: text, old: old))
                old = old.map { $0 + 1 }
            case " ":
                lines.append(Line(kind: .same, text: text, old: old, new: new))
                (old, new) = (old.map { $0 + 1 }, new.map { $0 + 1 })
            default: break
            }
        }
        return lines
    }

    // MARK: - Initializers

    /// A change whose `patch` an agent wrote, with or without its file names.
    public init(path: String, kind: Kind, patch: String) {
        let start =
            patch.hasPrefix("@@") ? patch.startIndex : patch.range(of: "\n@@").map { patch.index(after: $0.lowerBound) }
        let patch = start.map { String(patch[$0...]) } ?? ""
        self.path = path
        self.kind = kind
        self.patch = patch
        let lines = patch.split(separator: "\n")
        additions = lines.count { $0.hasPrefix("+") }
        deletions = lines.count { $0.hasPrefix("-") }
    }

    /// The change from `old` to `new`, which are the whole file unless `isPart`, when the lines have no numbers.
    public init(path: String, kind: Kind = .changed, from old: String, to new: String, isPart: Bool = false) {
        let (before, after) = (Self.split(old), Self.split(new))
        self.init(path: path, kind: kind, patch: Self.patch(from: before, to: after, isPart: isPart))
    }

    // MARK: - Actions

    private static func split(_ text: String) -> [Substring] {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true { lines.removeLast() }
        return lines
    }

    private static func patch(from old: [Substring], to new: [Substring], isPart: Bool) -> String {
        // What both begin and end with is most of a file, and never needs comparing.
        let head = zip(old, new).prefix { $0 == $1 }.count
        let tail = zip(old.dropFirst(head).reversed(), new.dropFirst(head).reversed()).prefix { $0 == $1 }.count
        let difference = new[head..<(new.count - tail)].difference(from: old[head..<(old.count - tail)])
        var removed: Set<Int> = []
        var inserted: Set<Int> = []
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed.insert(head + offset)
            case .insert(let offset, _, _): inserted.insert(head + offset)
            }
        }
        guard !removed.isEmpty || !inserted.isEmpty else { return "" }

        var rows: [(mark: Character, text: Substring, old: Int, new: Int)] = []
        var (i, j) = (0, 0)
        while i < old.count || j < new.count {
            if removed.contains(i) {
                rows.append(("-", old[i], i, j))
                i += 1
            } else if inserted.contains(j) {
                rows.append(("+", new[j], i, j))
                j += 1
            } else {
                rows.append((" ", old[i], i, j))
                (i, j) = (i + 1, j + 1)
            }
        }
        var hunks: [Range<Int>] = []
        for index in rows.indices where rows[index].mark != " " {
            let around = max(0, index - context)..<min(rows.count, index + context + 1)
            if let last = hunks.last, around.lowerBound <= last.upperBound {
                hunks[hunks.count - 1] = last.lowerBound..<around.upperBound
            } else {
                hunks.append(around)
            }
        }
        return hunks.map { hunk in
            let part = rows[hunk]
            let (before, after) = (part.count { $0.mark != "+" }, part.count { $0.mark != "-" })
            let start = part[hunk.lowerBound]
            let header =
                isPart
                ? "@@ @@"
                : "@@ -\(before == 0 ? start.old : start.old + 1),\(before) +\(after == 0 ? start.new : start.new + 1),\(after) @@"
            return ([header] + part.map { "\($0.mark)\($0.text)" }).joined(separator: "\n")
        }.joined(separator: "\n")
    }
}
