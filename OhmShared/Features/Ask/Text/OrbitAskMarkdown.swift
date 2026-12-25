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

    private struct FrozenPrefix {
        let look: String
        let prefixHash: Int
        let text: String
        let pieces: [Piece]
        let openFence: (mark: UInt8, length: Int)?
    }

    // MARK: - Static Variables

    private static let frozenLimit = 16
    private static let cache: NSCache<NSString, Pieces> = {
        let cache = NSCache<NSString, Pieces>()
        cache.countLimit = 2_000
        return cache
    }()
    private static var frozenEntries: [FrozenPrefix] = []

    // MARK: - Actions

    /// What `text` says, with its places in `page` as whole links.
    static func pieces(of text: String, about page: BrowserAskReadPage? = nil) -> [Piece] {
        let address = page.flatMap { URL(string: $0.address) }
        let look = address.map { "\($0.absoluteString) \(page?.mediaSeconds ?? 0)\n" } ?? "\n"
        let matched = longestFrozenMatch(for: text[...], look: look)
        let base = matched?.entry.pieces ?? []
        let active = parts(of: matched?.tail ?? text[...])
        if active.count >= 2, let last = active.last, last.contains("\n") {
            let stable = merge(base, readParts(active.dropLast(), look, address, page?.mediaSeconds))
            let newPrefix = String(text[..<last.startIndex])
            var openFence = matched?.entry.openFence
            let scanStart = matched?.tail.startIndex ?? text.startIndex
            if scanStart < last.startIndex {
                advanceFence(&openFence, over: text[scanStart..<last.startIndex].utf8)
            }
            storeFrozen(
                look: look, text: newPrefix, pieces: stable, openFence: openFence, replacingIndex: matched?.index)
            return merge(stable, readParts([last], look, address, page?.mediaSeconds))
        }
        if let index = matched?.index { promoteFrozen(at: index) }
        return merge(base, readParts(active, look, address, page?.mediaSeconds))
    }

    private static func readParts<S: Sequence>(
        _ parts: S, _ look: String, _ address: URL?, _ seconds: Double?
    ) -> [Piece] where S.Element == Substring {
        var pieces: [Piece] = []
        var pending: [BrowserAskMathParser.Block] = []
        for part in parts {
            for piece in read(String(part), look, address, seconds) {
                guard case .blocks(let more) = piece else {
                    if !pending.isEmpty {
                        pieces.append(.blocks(pending))
                        pending.removeAll(keepingCapacity: true)
                    }
                    pieces.append(piece)
                    continue
                }
                pending.append(contentsOf: more)
            }
        }
        if !pending.isEmpty { pieces.append(.blocks(pending)) }
        return pieces
    }

    private static func merge(_ first: [Piece], _ second: [Piece]) -> [Piece] {
        guard !first.isEmpty else { return second }
        guard !second.isEmpty else { return first }
        var result = first
        if case .blocks(let a) = first[first.count - 1], case .blocks(let b) = second[0] {
            result[result.count - 1] = .blocks(a + b)
            result.append(contentsOf: second.dropFirst())
        } else {
            result.append(contentsOf: second)
        }
        return result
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
            !isInsideCodeFence(before: line.startIndex, in: text)
        else { return text }
        return String(text[..<link.lowerBound])
    }

    private static func isInsideCodeFence(before lineStart: String.Index, in text: String) -> Bool {
        guard lineStart > text.startIndex else { return false }
        let matched = longestFrozenMatch(for: text[...], look: nil)
        var fence = matched?.entry.openFence
        let scanStart: String.Index
        if let matched, matched.tail.startIndex <= lineStart {
            scanStart = matched.tail.startIndex
        } else {
            fence = nil
            scanStart = text.startIndex
        }
        if scanStart < lineStart {
            advanceFence(&fence, over: text[scanStart..<lineStart].utf8)
        }
        return fence != nil
    }

    private nonisolated static let scratchpadMarkerUTF8 = Array("[scratchpad]".utf8)

    /// Strips a trailing standalone `[scratchpad]` line (never inside a code fence), and while streaming also hides
    /// any incomplete trailing prefix such as `[scratch` so the raw marker never flashes on screen.
    static func strippingScratchpad(from text: String, isStreaming: Bool) -> (text: String, showsScratchpad: Bool) {
        let utf8 = text.utf8
        var end = utf8.endIndex
        while end > utf8.startIndex {
            let prev = utf8.index(before: end)
            let byte = utf8[prev]
            if byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D {
                end = prev
            } else {
                break
            }
        }
        guard end > utf8.startIndex else { return (text, false) }

        var lineStart = end
        while lineStart > utf8.startIndex {
            let prev = utf8.index(before: lineStart)
            if utf8[prev] == 0x0A { break }
            lineStart = prev
        }
        var trimmedStart = lineStart
        while trimmedStart < end, utf8[trimmedStart] == 0x20 || utf8[trimmedStart] == 0x09 {
            trimmedStart = utf8.index(after: trimmedStart)
        }
        guard trimmedStart < end, utf8[trimmedStart] == UInt8(ascii: "[") else {
            return (text, false)
        }

        let tailCount = utf8.distance(from: trimmedStart, to: end)
        let marker = Self.scratchpadMarkerUTF8
        let isComplete = tailCount == marker.count
        guard isComplete || (isStreaming && tailCount < marker.count) else {
            return (text, false)
        }
        var cursor = trimmedStart
        for i in 0..<tailCount {
            let raw = utf8[cursor]
            let lower = (raw >= 0x41 && raw <= 0x5A) ? (raw + 32) : raw
            if lower != marker[i] { return (text, false) }
            cursor = utf8.index(after: cursor)
        }

        // Only scan for code fences when the last non-blank line actually matches `[scratchpad]` or its prefix.
        var fenceCount = 0
        var scan = utf8.startIndex
        while scan < lineStart {
            let lineEnd = utf8[scan..<lineStart].firstIndex(of: 0x0A) ?? lineStart
            var first = scan
            while first < lineEnd, utf8[first] == 0x20 || utf8[first] == 0x09 {
                first = utf8.index(after: first)
            }
            if first < lineEnd {
                let b0 = utf8[first]
                if b0 == 0x60 || b0 == 0x7E {
                    let i1 = utf8.index(after: first)
                    if i1 < lineEnd, utf8[i1] == b0 {
                        let i2 = utf8.index(after: i1)
                        if i2 < lineEnd, utf8[i2] == b0 { fenceCount += 1 }
                    }
                }
            }
            scan = lineEnd < lineStart ? utf8.index(after: lineEnd) : lineEnd
        }
        guard fenceCount.isMultiple(of: 2) else { return (text, false) }

        let before = text[..<lineStart].trimmingCharacters(in: .whitespacesAndNewlines)
        return (before, isComplete)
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
    nonisolated static func parts(of text: String) -> [Substring] { parts(of: text[...]) }

    /// The same split over a `Substring` without copying its UTF-8 bytes into an array.
    nonisolated static func parts(of text: Substring) -> [Substring] {
        var parts: [Substring] = []
        var from = text.startIndex
        forEachCut(in: text) { cut in
            if cut > from {
                parts.append(text[from..<cut])
                from = cut
            }
        }
        parts.append(text[from...])
        return parts
    }

    /// Only the trailing paragraph of `text`, scanning `UTF8View` in place with zero heap allocations.
    @MainActor
    static func lastPart(of text: Substring) -> Substring? {
        guard !text.isEmpty else { return nil }
        let start = longestFrozenMatch(for: text, look: nil)?.tail.startIndex ?? text.startIndex
        var lastCut = start
        forEachCut(in: text[start...]) { lastCut = $0 }
        return text[lastCut...]
    }

    private static func longestFrozenMatch(
        for text: Substring, look: String?
    ) -> (index: Int, entry: FrozenPrefix, tail: Substring)? {
        var best: (index: Int, entry: FrozenPrefix, tail: Substring)?
        for index in frozenEntries.indices.reversed() {
            let entry = frozenEntries[index]
            if let look, entry.look != look { continue }
            if let best, entry.text.utf8.count <= best.entry.text.utf8.count { continue }
            if let tail = tailAfterFrozen(in: text, frozenText: entry.text) {
                best = (index, entry, tail)
            }
        }
        return best
    }

    private static func storeFrozen(
        look: String, text: String, pieces: [Piece], openFence: (mark: UInt8, length: Int)?,
        replacingIndex: Int?
    ) {
        var hasher = Hasher()
        hasher.combine(look)
        hasher.combine(text)
        let hash = hasher.finalize()
        let entry = FrozenPrefix(look: look, prefixHash: hash, text: text, pieces: pieces, openFence: openFence)
        if let existing = frozenEntries.firstIndex(where: {
            $0.prefixHash == hash && $0.look == look && $0.text == text
        }) {
            frozenEntries[existing] = entry
            promoteFrozen(at: existing)
            return
        }
        if let replacingIndex {
            frozenEntries[replacingIndex] = entry
            promoteFrozen(at: replacingIndex)
            return
        }
        if frozenEntries.count >= frozenLimit { frozenEntries.removeFirst() }
        frozenEntries.append(entry)
    }

    private static func promoteFrozen(at index: Int) {
        guard index < frozenEntries.count - 1 else { return }
        let entry = frozenEntries.remove(at: index)
        frozenEntries.append(entry)
    }

    private static func tailAfterFrozen(in text: Substring, frozenText: String) -> Substring? {
        let prefixCount = frozenText.utf8.count
        guard prefixCount > 0, text.utf8.count > prefixCount, text.utf8.starts(with: frozenText.utf8) else {
            return nil
        }
        let tail = text[text.utf8.index(text.startIndex, offsetBy: prefixCount)...]
        guard let first = tail.utf8.first, first != 0x20, first != 0x09, first != 0x0D, first != 0x0A,
            !startsItem(tail.utf8)
        else { return nil }
        return tail
    }

    private nonisolated static func advanceFence(
        _ fence: inout (mark: UInt8, length: Int)?, over utf8: Substring.UTF8View
    ) {
        var start = utf8.startIndex
        while start < utf8.endIndex {
            let end = utf8[start...].firstIndex(of: 0x0A) ?? utf8.endIndex
            let line = utf8[start..<end]
            let wordsStart = line.firstIndex { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D } ?? line.endIndex
            let words = line[wordsStart...]
            if !words.isEmpty {
                if let open = fence {
                    let run = words.prefix { $0 == open.mark }.count
                    if run >= open.length, words.dropFirst(run).allSatisfy({ $0 <= 0x20 }) { fence = nil }
                } else if let first = words.first, first == 0x60 || first == 0x7E,
                    case let run = words.prefix(while: { $0 == first }).count, run >= 3
                {
                    fence = (first, run)
                }
            }
            start = end < utf8.endIndex ? utf8.index(after: end) : end
        }
    }

    private nonisolated static func forEachCut(in text: Substring, _ body: (String.Index) -> Void) {
        let utf8 = text.utf8
        var fence: (mark: UInt8, length: Int)?
        var closing: [UInt8]?
        var isAfterBlank = false
        var start = utf8.startIndex
        while start < utf8.endIndex {
            let end = utf8[start...].firstIndex(of: UInt8(ascii: "\n")) ?? utf8.endIndex
            let line = utf8[start..<end]
            let wordsStart =
                line.firstIndex { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D } ?? line.endIndex
            let words = line[wordsStart...]
            if words.isEmpty {
                isAfterBlank = true
            } else {
                if isAfterBlank, fence == nil, closing == nil, wordsStart == line.startIndex, !startsItem(words) {
                    body(start)
                }
                isAfterBlank = false
                if let open = fence {
                    let run = words.prefix { $0 == open.mark }.count
                    if run >= open.length, words.dropFirst(run).allSatisfy({ $0 <= 0x20 }) { fence = nil }
                } else if let mark = closing {
                    if contains(mark, in: words) { closing = nil }
                } else if let first = words.first, first == 0x60 || first == 0x7E,
                    case let run = words.prefix(while: { $0 == first }).count, run >= 3
                {
                    fence = (first, run)
                } else if let entry = enclosures.first(where: { words.starts(with: $0.opening) }) {
                    if !contains(entry.closing, in: words.dropFirst(entry.opening.count)) { closing = entry.closing }
                }
            }
            start = end < utf8.endIndex ? utf8.index(after: end) : end
        }
    }

    private nonisolated static let enclosures: [(opening: [UInt8], closing: [UInt8])] = [
        ("$$", "$$"), ("\\[", "\\]"), ("\\begin{", "\\end{"), ("<details", "</details>"),
    ].map { (Array($0.0.utf8), Array($0.1.utf8)) }

    private nonisolated static func startsItem(_ words: Substring.UTF8View) -> Bool {
        guard let first = words.first else { return false }
        let digits = words.prefix { $0 >= 0x30 && $0 <= 0x39 }.count
        if digits > 0 {
            let next = words.dropFirst(digits).first
            return digits <= 3 && (next == 0x2E || next == 0x29)
        }
        return first == 0xE2 || (matchesBullet(first) && words.dropFirst().first == 0x20)
    }

    private nonisolated static func matchesBullet(_ byte: UInt8) -> Bool {
        byte == 0x2D || byte == 0x2A || byte == 0x2B
    }

    private nonisolated static func contains(_ mark: [UInt8], in line: Substring.UTF8View) -> Bool {
        guard let first = mark.first, line.count >= mark.count else { return false }
        var index = line.startIndex
        let limit = line.index(line.endIndex, offsetBy: -mark.count)
        while index <= limit {
            if line[index] == first, line[index...].starts(with: mark) { return true }
            if index == limit { break }
            index = line.index(after: index)
        }
        return false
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
