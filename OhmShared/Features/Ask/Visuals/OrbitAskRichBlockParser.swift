import Foundation

// MARK: - Types

enum OrbitAskRichSegment: Equatable, Sendable {
    case markdown(String)
    case visual(OrbitAskVisualBlock)
}

/// Splits Markdown with `ohm-chart`, `ohm-visual`, `svg` or `mermaid` fences into
/// ordered segments, leaving prose, math, tables and other code fences alone.
enum OrbitAskRichBlockParser {
    // MARK: - Types

    private struct Fence {
        let character: Character
        let length: Int
        /// What follows the marker, as written.
        let info: String

        /// The visual the fence opens, when its language names one.
        var kind: OrbitAskVisualKind? {
            guard opens, let language = info.lowercased().split(whereSeparator: \.isWhitespace).first else {
                return nil
            }
            return OrbitAskVisualKind.named(String(language))
        }
        var attributes: String {
            info.firstIndex(where: \.isWhitespace).map { String(info[$0...]) } ?? ""
        }
        /// A backtick in the rest of a backtick line makes it inline code.
        var opens: Bool { character != "`" || !info.contains("`") }

        init?(_ line: Substring) {
            let trimmed = line.drop { $0 == " " || $0 == "\t" }
            guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
            let length = trimmed.prefix { $0 == first }.count
            guard length >= 3 else { return nil }
            character = first
            self.length = length
            info = trimmed.dropFirst(length).trimmingCharacters(in: .whitespaces)
        }

        func closes(_ open: Fence) -> Bool {
            character == open.character && length >= open.length && info.isEmpty
        }
    }

    // MARK: - Actions

    static func containsRichVisual(_ text: String) -> Bool {
        if opensVisual(unfinishedLine: text[...]) { return true }
        guard text.contains("```") || text.contains("~~~") else { return false }
        guard OrbitAskVisualKind.all.contains(where: { text.range(of: $0.name, options: .caseInsensitive) != nil })
        else { return false }
        var start = text.startIndex
        while start < text.endIndex {
            let end = text[start...].firstIndex(of: "\n") ?? text.endIndex
            let line = text[start..<end]
            let trimmed = line.drop { $0 == " " || $0 == "\t" }
            if let first = trimmed.utf8.first, first == 0x60 || first == 0x7E, Fence(trimmed)?.kind != nil {
                return true
            }
            start = end < text.endIndex ? text.index(after: end) : end
        }
        return false
    }

    /// The segments of `markdown`. A visual whose fence is still open is one
    /// already, marked incomplete, so its code never shows while it streams.
    static func parse(_ markdown: String) -> [OrbitAskRichSegment] {
        guard containsRichVisual(markdown) else {
            return markdown.isEmpty ? [] : [.markdown(markdown)]
        }
        var segments: [OrbitAskRichSegment] = []
        var prose: [String] = []
        var body: [String] = []
        var visual: (fence: Fence, kind: OrbitAskVisualKind)?
        var code: Fence?

        func flushProse() {
            let joined = prose.joined(separator: "\n").trimmingCharacters(in: .newlines)
            prose.removeAll()
            if !joined.isEmpty { segments.append(.markdown(joined)) }
        }
        func finishVisual(isComplete: Bool) {
            guard let open = visual else { return }
            let source = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            visual = nil
            body.removeAll()
            guard !source.isEmpty || !isComplete else { return }
            segments.append(
                .visual(
                    OrbitAskVisualBlock(
                        kind: open.kind, source: source, isComplete: isComplete, attributes: open.fence.attributes)))
        }

        let lines = markdown.components(separatedBy: "\n")
        for (index, line) in lines.enumerated() {
            let fence = Fence(line[...])
            if let open = visual {
                if fence?.closes(open.fence) == true { finishVisual(isComplete: true) } else { body.append(line) }
                continue
            }
            if let open = code {
                prose.append(line)
                if fence?.closes(open) == true { code = nil }
                continue
            }
            // Until it ends, the line that opens a visual says neither its title
            // nor its height, so nothing of it shows.
            if index == lines.count - 1, opensVisual(unfinishedLine: line[...]) { continue }
            if let fence, let kind = fence.kind {
                flushProse()
                visual = (fence, kind)
                continue
            }
            if let fence, fence.opens { code = fence }
            prose.append(line)
        }
        finishVisual(isComplete: false)
        flushProse()
        return segments
    }

    /// Whether the last line of `text`, still being written, opens a visual or may turn out to.
    private static func opensVisual(unfinishedLine text: Substring) -> Bool {
        let line = text.lastIndex(of: "\n").map { text[text.index(after: $0)...] } ?? text
        let utf8 = line.utf8
        if let first = utf8.first, first == 0x60 || first == 0x7E, utf8.count <= 2, utf8.allSatisfy({ $0 == first }) {
            return true
        }
        let trimmed = line.drop { $0 == " " || $0 == "\t" }
        guard let first = trimmed.utf8.first, first == 0x60 || first == 0x7E,
            let fence = Fence(trimmed), fence.opens
        else { return false }
        let language = fence.info.lowercased()
        return fence.kind != nil || OrbitAskVisualKind.all.contains { $0.name.hasPrefix(language) }
    }
}
