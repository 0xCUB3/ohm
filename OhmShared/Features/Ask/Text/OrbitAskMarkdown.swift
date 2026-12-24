import Foundation
import OhmCore
import OhmPageProbe

/// Reads a reply as it grows. It is taken apart where one paragraph can't reach into the next, and each part is read
/// once, so a long reply streams as fast as a short one.
@MainActor
enum OrbitAskMarkdown {
    // MARK: - Types

    enum Piece: Equatable {
        case blocks([BrowserAskMathParser.Block])
        case visual(OrbitAskVisualBlock)
    }

    private final class Pieces {
        let pieces: [Piece]
        init(_ pieces: [Piece]) { self.pieces = pieces }
    }

    // MARK: - Static Variables

    private static let cache: NSCache<NSString, Pieces> = {
        let cache = NSCache<NSString, Pieces>()
        cache.countLimit = 2_000
        return cache
    }()

    // MARK: - Actions

    /// What `text` says, with its places in `page` as whole links.
    static func pieces(of text: String, about page: BrowserAskReadPage? = nil) -> [Piece] {
        let address = page.flatMap { URL(string: $0.address) }
        let look = address.map { "\($0.absoluteString) \(page?.mediaSeconds ?? 0)\n" } ?? "\n"
        var pieces: [Piece] = []
        for part in parts(of: text) {
            for piece in read(String(part), look, address, page?.mediaSeconds) {
                if case .blocks(let more) = piece, case .blocks(let blocks)? = pieces.last {
                    pieces[pieces.count - 1] = .blocks(blocks + more)
                } else {
                    pieces.append(piece)
                }
            }
        }
        return pieces
    }

    /// `text` without a link at its end that is still being written, which would change its words as it closes.
    static func withWholeLinks(_ text: String) -> String {
        let line = text.suffix(from: text.lastIndex(where: \.isNewline).map(text.index(after:)) ?? text.startIndex)
        // `[words`, `[words]`, `[words](address`, or an address that goes on.
        guard
            let link = line.firstMatch(of: /\[!\[[^\[\]]*(?:\](?:\([^()\s]*(?:\)(?:\](?:\([^()\s]*)?)?)?)?)?$/)?.range
                ?? line.firstMatch(of: /!?\[[^\[\]]{0,300}(?:\](?:\([^()\s]*)?)?$/)?.range
                ?? line.firstMatch(of: /https?:\/\/\S*$/)?.range,
            // Code has brackets of its own, and so has an equation.
            !line[..<link.lowerBound].hasSuffix("\\"),
            // The address of a link that just closed isn't one by itself.
            !line[..<link.lowerBound].hasSuffix("]("),
            line[..<link.lowerBound].count(where: { $0 == "`" }).isMultiple(of: 2),
            text.ranges(of: "\n```").count.isMultiple(of: 2) != text.hasPrefix("```")
        else { return text }
        return String(text[..<link.lowerBound])
    }

    /// Strips a trailing standalone `[scratchpad]` line (never inside a code fence), and while streaming also hides
    /// any incomplete trailing prefix such as `[scratch` so the raw marker never flashes on screen.
    static func strippingScratchpad(from text: String, isStreaming: Bool) -> (text: String, showsScratchpad: Bool) {
        guard text.contains("[") else { return (text, false) }
        let fenceLines = text.split(separator: "\n", omittingEmptySubsequences: false).filter { line in
            let trimmed = line.drop { $0 == " " || $0 == "\t" }
            return trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~")
        }
        guard fenceLines.count.isMultiple(of: 2) else { return (text, false) }

        let marker = "[scratchpad]"
        var end = text.endIndex
        while end > text.startIndex, text[text.index(before: end)].isWhitespace {
            end = text.index(before: end)
        }
        let lastLineStart = text[..<end].lastIndex(of: "\n").map(text.index(after:)) ?? text.startIndex
        let lastLine = text[lastLineStart..<end].trimmingCharacters(in: .whitespaces).lowercased()

        if lastLine == marker {
            let before = text[..<lastLineStart].trimmingCharacters(in: .whitespacesAndNewlines)
            return (before, true)
        }
        if isStreaming, !lastLine.isEmpty, lastLine.hasPrefix("["), marker.hasPrefix(lastLine) {
            let before = text[..<lastLineStart].trimmingCharacters(in: .whitespacesAndNewlines)
            return (before, false)
        }
        return (text, false)
    }

    /// The files of the device the chat runs on that `text` shows as pictures, videos and sounds.
    static func files(in text: String) -> [String] {
        guard text.contains("![") else { return [] }
        return pieces(of: text, about: nil).flatMap { piece -> [String] in
            guard case .blocks(let blocks) = piece else { return [] }
            return blocks.flatMap { block -> [String] in
                switch block {
                case .pictures(let pictures): pictures.compactMap { path(of: $0.source) }
                case .table(let headers, _, let rows):
                    (headers + rows.flatMap(\.self)).compactMap(BrowserAskMathParser.pictures).flatMap(\.self)
                        .compactMap { path(of: $0.source) }
                case .details(_, let body): files(in: body)
                default: []
                }
            }
        }
    }

    /// The files of the device the chat runs on that `text` links to, such as `[textbook](pdfs/book.pdf#page=3)`.
    static func linkedFiles(in text: String) -> [String] {
        guard text.contains("](") else { return [] }
        return pieces(of: text, about: nil).flatMap { piece -> [String] in
            guard case .blocks(let blocks) = piece else { return [] }
            return blocks.flatMap(linkedFiles(in:))
        }
    }

    /// Returns `(title, link)` when `line` is nothing but one standalone Markdown file link.
    static func standaloneFileLink(in line: String) -> (title: String, link: ChatFileLink)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("["), !trimmed.hasPrefix("![") else { return nil }
        guard let match = trimmed.wholeMatch(of: /\[([^\]]+)\]\(\s*<?([^)>\s]+)>?(?:\s+"[^"]*")?\s*\)/) else {
            return nil
        }
        guard let link = ChatFileLink(target: String(match.2)) else { return nil }
        return (String(match.1), link)
    }

    /// Where the file `source` names is (`/abs/path`, `~/path`, or `file://`), or nil when it is an address on the web.
    nonisolated static func path(of source: String) -> String? {
        if source.hasPrefix("/") {
            return (source.removingPercentEncoding ?? source)
        }
        if source.hasPrefix("~/") {
            let relative = String(source.dropFirst(2))
            let decoded = relative.removingPercentEncoding ?? relative
            return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent(decoded).standardizedFileURL.path
        }
        return URL(string: source).flatMap { $0.isFileURL ? $0.path(percentEncoded: false) : nil }
    }

    private static func linkedFiles(in block: BrowserAskMathParser.Block) -> [String] {
        switch block {
        case .paragraph(let body), .heading(_, let body):
            fileLinks(in: body)
        case .list(let items):
            items.flatMap { fileLinks(in: $0.text) }
        case .table(let headers, _, let rows):
            (headers + rows.flatMap(\.self)).flatMap(fileLinks(in:))
        case .pictures(let pictures):
            pictures.compactMap { $0.page.flatMap(ChatFileLink.init(target:))?.path }
        case .details(_, let body):
            linkedFiles(in: body)
        case .code, .displayMath, .divider:
            []
        }
    }

    private static func fileLinks(in markdown: String) -> [String] {
        BrowserAskRichParagraph.inlineMarkdown(markdown).runs.compactMap { run in
            run.link.flatMap(ChatFileLink.init(url:))?.path
        }
    }

    private static func read(_ part: String, _ look: String, _ address: URL?, _ seconds: Double?) -> [Piece] {
        let key = (look + part) as NSString
        if let hit = cache.object(forKey: key) { return hit.pieces }
        let text = address.map { PagePlace.linking(part, in: $0, mediaSeconds: seconds) } ?? part
        let pieces = OrbitAskRichBlockParser.parse(text).map { segment -> Piece in
            switch segment {
            case .markdown(let text): .blocks(BrowserAskMathParser.blocks(in: text))
            case .visual(let block): .visual(block)
            }
        }
        cache.setObject(Pieces(pieces), forKey: key)
        return pieces
    }

    /// `text` cut at each blank line that ends whatever came before it: never inside code, an equation, a list or
    /// something folded away.
    nonisolated static func parts(of text: String) -> [Substring] {
        let bytes = Array(text.utf8)
        var cuts: [Int] = []
        var fence: (mark: UInt8, length: Int)?
        /// What ends the equation or folded part the line is in.
        var closing: [UInt8]?
        var isAfterBlank = false
        var start = 0
        while start < bytes.count {
            let end = bytes[start...].firstIndex(of: UInt8(ascii: "\n")) ?? bytes.count
            let line = bytes[start..<end]
            let words = line.drop { $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\t") || $0 == UInt8(ascii: "\r") }
            if words.isEmpty {
                isAfterBlank = true
            } else {
                let isInside = fence != nil || closing != nil
                if isAfterBlank, !isInside, words.startIndex == line.startIndex, !startsItem(words) {
                    cuts.append(start)
                }
                isAfterBlank = false
                if let open = fence {
                    let run = words.prefix { $0 == open.mark }.count
                    if run >= open.length, words.dropFirst(run).allSatisfy({ $0 <= 0x20 }) { fence = nil }
                } else if let mark = closing {
                    if contains(mark, in: words) { closing = nil }
                } else if let first = words.first, first == UInt8(ascii: "`") || first == UInt8(ascii: "~"),
                    case let run = words.prefix(while: { $0 == first }).count, run >= 3
                {
                    fence = (first, run)
                } else {
                    for (opening, mark) in enclosures where words.starts(with: opening) {
                        if !contains(mark, in: words.dropFirst(opening.count)) { closing = mark }
                        break
                    }
                }
            }
            start = end + 1
        }
        var parts: [Substring] = []
        var from = text.startIndex
        for cut in cuts where cut > 0 {
            let to = text.utf8.index(text.startIndex, offsetBy: cut)
            parts.append(text[from..<to])
            from = to
        }
        parts.append(text[from...])
        return parts
    }

    private nonisolated static let enclosures: [(opening: [UInt8], closing: [UInt8])] = [
        ("$$", "$$"), ("\\[", "\\]"), ("\\begin{", "\\end{"), ("<details", "</details>"),
    ].map { (Array($0.0.utf8), Array($0.1.utf8)) }

    /// Whether a line begins a list's item, which may go on with the list above it.
    private nonisolated static func startsItem(_ words: ArraySlice<UInt8>) -> Bool {
        guard let first = words.first else { return false }
        let digits = words.prefix { $0 >= 0x30 && $0 <= 0x39 }.count
        if digits > 0 {
            let rest = words.dropFirst(digits)
            return digits <= 3 && (rest.first == UInt8(ascii: ".") || rest.first == UInt8(ascii: ")"))
        }
        // The first byte of a bullet that isn't ASCII, or a mark with a space after it.
        return first == 0xE2 || ("-*+".utf8.contains(first) && words.dropFirst().first == UInt8(ascii: " "))
    }

    private nonisolated static func contains(_ mark: [UInt8], in line: ArraySlice<UInt8>) -> Bool {
        guard line.count >= mark.count else { return false }
        return (line.startIndex...(line.endIndex - mark.count)).contains { line[$0...].starts(with: mark) }
    }
}

extension BrowserAskThread {
    /// The files its replies show, with what the agent said and the pictures its steps inspected on the way to them.
    @MainActor
    var shownFiles: [String] {
        turns.flatMap { turn in
            OrbitAskMarkdown.files(in: turn.reply) + OrbitAskMarkdown.files(in: turn.reasoning)
                + turn.steps.compactMap { $0.picture(in: workspacePath) }
        }
    }

    /// Every file its replies embed, inspect, or link to, which a paired device may fetch piece by piece.
    @MainActor
    var shareableFiles: [String] {
        turns.flatMap { turn in
            OrbitAskMarkdown.files(in: turn.reply) + OrbitAskMarkdown.files(in: turn.reasoning)
                + turn.steps.compactMap { $0.picture(in: workspacePath) }
                + OrbitAskMarkdown.linkedFiles(in: turn.reply)
        }
    }
}
