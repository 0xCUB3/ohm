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

        init?(_ line: String) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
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
        if opensVisual(unfinishedLine: text) { return true }
        guard text.contains("```") || text.contains("~~~") else { return false }
        guard OrbitAskVisualKind.all.contains(where: { text.range(of: $0.name, options: .caseInsensitive) != nil })
        else { return false }
        return text.split(separator: "\n").contains { Fence(String($0))?.kind != nil }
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
            let fence = Fence(line)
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
            if index == lines.count - 1, opensVisual(unfinishedLine: line) { continue }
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
    private static func opensVisual(unfinishedLine text: String) -> Bool {
        let line = text.lastIndex(of: "\n").map { String(text[text.index(after: $0)...]) } ?? text
        if ["`", "``", "~", "~~"].contains(line) { return true }
        guard let fence = Fence(line), fence.opens else { return false }
        let language = fence.info.lowercased()
        return fence.kind != nil || OrbitAskVisualKind.all.contains { $0.name.hasPrefix(language) }
    }
}
