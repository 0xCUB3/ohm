import Foundation
import OhmCore
import OhmPageProbe

/// Reads a reply as it grows. It is taken apart where one paragraph can't reach into the next, and each part is read
/// once, so a long reply streams as fast as a short one.
enum OrbitAskMarkdown {
    // MARK: - Types

    enum Piece: Equatable {
        case blocks([BrowserAskMathParser.Block])
        case visual(OrbitAskVisualBlock)
    }

    /// Keep finished runs in their original storage while the tail streams.
    /// Adjacent prose shares one native selection, even across a frozen cut.
    struct Rendered {
        // MARK: - Variables

        private var prefix: ArraySlice<Piece>
        private var tail: [Piece]
        private var continuing: [BrowserAskMathParser.Block]
        var indices: Range<Int> { 0..<(prefix.count + tail.count) }

        /// Flatten when freezing a new cut or inspecting the whole reply.
        var pieces: [Piece] {
            var all = Array(prefix)
            if !continuing.isEmpty, case .blocks(let after) = tail.first {
                all.append(.blocks(continuing + after))
                all.append(contentsOf: tail.dropFirst())
            } else {
                all.append(contentsOf: tail)
            }
            return all
        }

        /// A disclosure renders its own reply when opened. Its pictures can't replace links outside it.
        @MainActor
        var visibleEmbeddedSources: [String] {
            var sources: [String] = []
            for index in indices {
                guard case .blocks(let blocks) = self[index] else { continue }
                for block in blocks {
                    if case .details = block { continue }
                    OrbitAskMarkdown.collectFiles(in: block, links: false, &sources)
                }
            }
            return sources
        }

        // MARK: - Initializers

        init(_ finished: [Piece], _ active: [Piece]) {
            if case .blocks(let before) = finished.last, case .blocks(let after) = active.first,
                before.last?.isText == true, after.first?.isText == true
            {
                prefix = finished.dropLast()
                continuing = before
            } else {
                prefix = finished[...]
                continuing = []
            }
            tail = active
        }

        // MARK: - Actions - Reply blocks

        /// Transform in reading order without joining the frozen prose to the streaming tail.
        func replacingBlocks(_ transform: ([BrowserAskMathParser.Block]) -> [BrowserAskMathParser.Block]?) -> Self {
            var result = self
            for index in prefix.indices {
                if case .blocks(let blocks) = prefix[index], let changed = transform(blocks) {
                    result.prefix[index] = .blocks(changed)
                }
            }
            result.continuing = transform(continuing) ?? continuing
            for index in tail.indices {
                if case .blocks(let blocks) = tail[index], let changed = transform(blocks) {
                    result.tail[index] = .blocks(changed)
                }
            }
            return result
        }

        func precedingText(at index: Int) -> [BrowserAskMathParser.Block] {
            index == prefix.count ? continuing : []
        }

        subscript(index: Int) -> Piece {
            index < prefix.count ? prefix[index] : tail[index - prefix.count]
        }
    }

    private typealias Fence = (mark: UInt8, length: Int)

    private final class PartKey: NSObject {
        let look: String
        let text: String
        let cachedHash: Int

        init(look: String, text: String) {
            self.look = look
            self.text = text
            var hasher = Hasher()
            hasher.combine(look)
            for byte in text.utf8 { hasher.combine(byte) }
            cachedHash = hasher.finalize()
        }

        override var hash: Int { cachedHash }
        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? PartKey else { return false }
            return cachedHash == other.cachedHash && look == other.look && text.utf8.elementsEqual(other.text.utf8)
        }
    }

    private final class Pieces: @unchecked Sendable {
        let pieces: [Piece]
        init(_ pieces: [Piece]) { self.pieces = pieces }
    }

    private struct FrozenPrefix: @unchecked Sendable {
        let look: String
        let text: String
        let pieces: [Piece]
        let openFence: Fence?
    }

    // MARK: - Static Variables

    private static let frozenLimit = 16
    private static let frozenLock = NSLock()
    nonisolated(unsafe) private static let cache: NSCache<PartKey, Pieces> = {
        let cache = NSCache<PartKey, Pieces>()
        cache.countLimit = 2_000
        #if os(macOS)
            cache.totalCostLimit = 4 << 20
        #else
            cache.totalCostLimit = 2 << 20
        #endif
        return cache
    }()
    nonisolated(unsafe) private static var frozenEntries: [FrozenPrefix] = []
    private static let scratchpadMarkerUTF8 = Array("[scratchpad]".utf8)
    private static let enclosures: [(opening: [UInt8], closing: [UInt8])] = [
        ("$$", "$$"), ("\\[", "\\]"), ("\\begin{", "\\end{"), ("<details", "</details>"),
    ].map { (Array($0.0.utf8), Array($0.1.utf8)) }

    // MARK: - Actions

    /// Drops parsed Markdown blocks and frozen streaming prefixes under memory pressure.
    static func relieveMemoryPressure() {
        cache.removeAllObjects()
        frozenLock.withLock { frozenEntries.removeAll() }
    }

    /// Drops frozen prefixes that do not match any currently streaming reply.
    static func pruneFrozenEntries(keeping activeTexts: [String]) {
        frozenLock.withLock {
            guard !frozenEntries.isEmpty else { return }
            if activeTexts.isEmpty {
                frozenEntries.removeAll()
                return
            }
            frozenEntries.removeAll { entry in
                !activeTexts.contains { $0.utf8.starts(with: entry.text.utf8) }
            }
        }
    }

    /// Populates Markdown and code-span caches off the main actor without evicting streaming prefixes.
    static func prewarm(_ text: String, about page: BrowserAskReadPage? = nil) {
        for piece in pieces(of: text, about: page) {
            guard case .blocks(let blocks) = piece else { continue }
            for case .code(let language, let code) in blocks {
                OrbitCodeLanguage.named(language).prewarm(code)
            }
        }
    }

    /// What `text` says, with its places in `page` as whole links.
    static func pieces(of text: String, about page: BrowserAskReadPage? = nil) -> [Piece] {
        rendered(of: text, about: page, cachesPrefix: false).pieces
    }

    static func rendered(of text: String, about page: BrowserAskReadPage?, cachesPrefix: Bool = true) -> Rendered {
        let address = page.flatMap { URL(string: $0.address) }
        let look = address.map { "\($0.absoluteString) \(page?.mediaSeconds ?? 0)\n" } ?? "\n"
        let matched = longestFrozenMatch(for: text[...], look: look, promote: true)
        let base = matched?.entry.pieces ?? []
        let active = parts(of: matched?.tail ?? text[...])
        // Once four bytes have arrived, even a three-digit list marker
        // can no longer grow across this cut. Don't wait a whole paragraph.
        if cachesPrefix, active.count >= 2, let last = active.last, last.utf8.count >= 4 || last.contains("\n") {
            let stable = Rendered(base, readParts(active.dropLast(), look, address, page?.mediaSeconds)).pieces
            var openFence = matched?.entry.openFence
            let scanStart = matched?.tail.startIndex ?? text.startIndex
            if scanStart < last.startIndex { advanceFence(&openFence, over: text[scanStart..<last.startIndex].utf8) }
            storeFrozen(
                look: look, text: String(text[..<last.startIndex]), pieces: stable,
                openFence: openFence, replacingText: matched?.entry.text)
            return Rendered(stable, readParts([last], look, address, page?.mediaSeconds))
        }
        return Rendered(base, readParts(active, look, address, page?.mediaSeconds))
    }

    /// `text` without a link at its end that is still being written, which would change its words as it closes.
    static func withWholeLinks(_ text: String) -> String {
        let utf8 = text.utf8
        let lineStart = utf8.lastIndex(of: 0x0A).map(utf8.index(after:)) ?? utf8.startIndex
        let line = text[lineStart...]
        guard line.utf8.contains(0x5B) || line.utf8.contains(0x3A) else { return text }
        guard
            let link = line.firstMatch(of: /\[!\[[^\[\]]*(?:\](?:\([^()\s]*(?:\)(?:\](?:\([^()\s]*)?)?)?)?)?$/)?.range
                ?? line.firstMatch(of: /!?\[[^\[\]]{0,300}(?:\](?:\([^()\s]*)?)?$/)?.range
                ?? line.firstMatch(of: /https?:\/\/\S*$/)?.range,
            !line[..<link.lowerBound].hasSuffix("\\"),
            !line[..<link.lowerBound].hasSuffix("]("),
            line[..<link.lowerBound].utf8.count(where: { $0 == 0x60 }).isMultiple(of: 2),
            !isInsideCodeFence(before: line.startIndex, in: text)
        else { return text }
        return String(text[..<link.lowerBound])
    }

    /// Strips a trailing standalone `[scratchpad]` line (never inside a code fence), and while streaming also hides
    /// any incomplete trailing prefix such as `[scratch` so the raw marker never flashes on screen.
    static func strippingScratchpad(from text: String, isStreaming: Bool) -> (text: String, showsScratchpad: Bool) {
        let utf8 = text.utf8
        var end = utf8.endIndex
        while end > utf8.startIndex {
            let prev = utf8.index(before: end)
            let b = utf8[prev]
            guard b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D else { break }
            end = prev
        }
        guard end > utf8.startIndex else { return (text, false) }
        let lineStart = utf8[..<end].lastIndex(of: 0x0A).map(utf8.index(after:)) ?? utf8.startIndex
        var trimmed = lineStart
        while trimmed < end, utf8[trimmed] == 0x20 || utf8[trimmed] == 0x09 { trimmed = utf8.index(after: trimmed) }
        let count = utf8.distance(from: trimmed, to: end)
        let marker = Self.scratchpadMarkerUTF8
        let isComplete = count == marker.count
        guard trimmed < end, utf8[trimmed] == 0x5B, isComplete || (isStreaming && count < marker.count) else {
            return (text, false)
        }
        var cursor = trimmed
        for i in 0..<count {
            let raw = utf8[cursor]
            if ((raw >= 0x41 && raw <= 0x5A) ? raw + 32 : raw) != marker[i] { return (text, false) }
            cursor = utf8.index(after: cursor)
        }
        guard !isInsideCodeFence(before: lineStart, in: text) else { return (text, false) }
        return (text[..<lineStart].trimmingCharacters(in: .whitespacesAndNewlines), isComplete)
    }

    /// The files of the device the chat runs on that `text` shows as pictures, videos and sounds.
    @MainActor
    static func files(in text: String) -> [String] {
        embeddedSources(in: text).compactMap(path(of:))
    }

    @MainActor
    private static func embeddedSources(in text: String) -> [String] {
        var result: [String] = []
        collectFiles(in: text, links: false, &result)
        return result
    }

    /// The files of the device the chat runs on that `text` links to, such as `[textbook](pdfs/book.pdf#page=3)`.
    @MainActor
    static func linkedFiles(in text: String) -> [String] {
        var result: [String] = []
        collectFiles(in: text, links: true, &result)
        return result
    }

    /// The raster image files that `text` links to, such as `[chart.png](charts/sales.png)`.
    @MainActor
    static func linkedImageFiles(in text: String) -> [String] {
        linkedFiles(in: text).filter(ChatFileLink.isImagePath)
    }

    /// Returns `(title, link)` when `line` is nothing but one standalone Markdown file link.
    static func standaloneFileLink(in line: String) -> (title: String, link: ChatFileLink)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("["), !trimmed.hasPrefix("![") else { return nil }
        guard let match = trimmed.wholeMatch(of: /\[([^\]]+)\]\(\s*<?([^)>\s]+)>?(?:\s+"[^"]*")?\s*\)/),
            let link = ChatFileLink(target: String(match.2))
        else { return nil }
        return (String(match.1), link)
    }

    /// Compare files in the chat's workspace, even when the paired Mac needs the original relative path.
    nonisolated static func pictureIdentity(of source: String, in workspacePath: String?) -> String {
        guard let file = ChatFileLink(target: source) else {
            return URL(string: source)?.standardized.absoluteString ?? source
        }
        return pictureIdentity(path: file.path, in: workspacePath)
    }

    /// A ChatFileLink has already decoded percent escapes.
    nonisolated static func pictureIdentity(path: String, in workspacePath: String?) -> String {
        if let resolved = ChatFileLink.resolve(path, in: workspacePath) {
            return URL(filePath: resolved, directoryHint: .notDirectory).standardizedFileURL.path(percentEncoded: false)
        }
        var relative = URLComponents()
        relative.path = path
        return relative.url?.standardized.path(percentEncoded: false) ?? path
    }

    /// Local paths for Made Files. Keep relative embeds out of the paired device's file access list.
    @MainActor
    static func shownPaths(in text: String, workspacePath: String?) -> Set<String> {
        let embedded = embeddedSources(in: text).map { pictureIdentity(of: $0, in: workspacePath) }
        let linked = linkedImageFiles(in: text).map { pictureIdentity(path: $0, in: workspacePath) }
        return Set((embedded + linked).filter { $0.hasPrefix("/") })
    }

    /// Where the file `source` names is (`/abs/path`, `~/path`, or `file://`), or nil when it is an address on the web.
    nonisolated static func path(of source: String) -> String? {
        if source.hasPrefix("/") {
            return source.utf8.contains(0x25) ? (source.removingPercentEncoding ?? source) : source
        }
        if source.hasPrefix("~/") {
            let relative = String(source.dropFirst(2))
            let decoded = relative.utf8.contains(0x25) ? (relative.removingPercentEncoding ?? relative) : relative
            return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent(decoded).standardizedFileURL.path
        }
        return URL(string: source).flatMap { $0.isFileURL ? $0.path(percentEncoded: false) : nil }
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
    static func lastPart(of text: Substring) -> Substring? {
        guard !text.isEmpty else { return nil }
        let start = longestFrozenMatch(for: text, look: nil)?.tail.startIndex ?? text.startIndex
        var lastCut = start
        forEachCut(in: text[start...]) { lastCut = $0 }
        return text[lastCut...]
    }

    // MARK: - Actions - Private

    private static func readParts<S: Sequence>(
        _ parts: S, _ look: String, _ address: URL?, _ seconds: Double?
    ) -> [Piece] where S.Element == Substring {
        var pieces: [Piece] = []
        var pending: [BrowserAskMathParser.Block] = []
        func flush() {
            guard !pending.isEmpty else { return }
            pieces.append(.blocks(pending))
            pending = []
        }
        for part in parts {
            for piece in read(part, look, address, seconds) {
                switch piece {
                case .blocks(let blocks):
                    for block in blocks {
                        if block.isText {
                            pending.append(block)
                        } else {
                            flush()
                            pieces.append(.blocks([block]))
                        }
                    }
                case .visual:
                    flush()
                    pieces.append(piece)
                }
            }
        }
        flush()
        return pieces
    }

    private static func read(_ part: Substring, _ look: String, _ address: URL?, _ seconds: Double?) -> [Piece] {
        let raw = String(part)
        let key = PartKey(look: look, text: raw)
        if let hit = cache.object(forKey: key) { return hit.pieces }
        let text = address.map { PagePlace.linking(raw, in: $0, mediaSeconds: seconds) } ?? raw
        let pieces = OrbitAskRichBlockParser.parse(text).map { segment -> Piece in
            switch segment {
            case .markdown(let text): .blocks(BrowserAskMathParser.blocks(in: text))
            case .visual(let block): .visual(block)
            }
        }
        let cost = max(64, (look.utf8.count + raw.utf8.count) * 2 + raw.utf8.count * 4 + pieces.count * 256)
        cache.setObject(Pieces(pieces), forKey: key, cost: cost)
        return pieces
    }

    private static func isInsideCodeFence(before lineStart: String.Index, in text: String) -> Bool {
        guard lineStart > text.startIndex else { return false }
        let matched = longestFrozenMatch(for: text[...], look: nil).flatMap {
            $0.tail.startIndex <= lineStart ? $0 : nil
        }
        var fence = matched?.entry.openFence
        let scanStart = matched?.tail.startIndex ?? text.startIndex
        if scanStart < lineStart { advanceFence(&fence, over: text[scanStart..<lineStart].utf8) }
        return fence != nil
    }

    @MainActor
    private static func collectFiles(in text: String, links: Bool, _ result: inout [String]) {
        guard text.contains(links ? "](" : "![") else { return }
        for piece in pieces(of: text, about: nil) {
            guard case .blocks(let blocks) = piece else { continue }
            for block in blocks { collectFiles(in: block, links: links, &result) }
        }
    }

    @MainActor
    private static func collectFiles(in block: BrowserAskMathParser.Block, links: Bool, _ result: inout [String]) {
        switch block {
        case .paragraph(let body), .heading(_, let body):
            if links { appendFileLinks(in: body, &result) }
        case .list(let items):
            if links { for item in items { appendFileLinks(in: item.text, &result) } }
        case .table(let headers, _, let rows):
            func scan(_ cell: String, into result: inout [String]) {
                if links {
                    appendFileLinks(in: cell, &result)
                } else {
                    for picture in BrowserAskMathParser.pictures(in: cell) ?? [] {
                        result.append(picture.source)
                    }
                }
            }
            for cell in headers { scan(cell, into: &result) }
            for row in rows { for cell in row { scan(cell, into: &result) } }
        case .pictures(let pictures):
            for picture in pictures {
                let found =
                    links ? picture.page.flatMap(ChatFileLink.init(target:))?.path : picture.source
                if let found { result.append(found) }
            }
        case .details(_, let body): collectFiles(in: body, links: links, &result)
        case .code, .displayMath, .divider: break
        }
    }

    @MainActor
    private static func appendFileLinks(in markdown: String, _ result: inout [String]) {
        for run in BrowserAskRichParagraph.inlineRuns(in: markdown) {
            switch run {
            case .attributed(let attributed):
                for inner in attributed.runs {
                    if let path = inner.link.flatMap(ChatFileLink.init(url:))?.path { result.append(path) }
                }
            case .math(_, _, let url):
                if let path = url.flatMap(ChatFileLink.init(url:))?.path { result.append(path) }
            }
        }
    }

    private static func longestFrozenMatch(
        for text: Substring, look: String?, promote: Bool = false
    ) -> (entry: FrozenPrefix, tail: Substring)? {
        frozenLock.withLock {
            var best: (index: Int, entry: FrozenPrefix, tail: Substring)?
            for index in frozenEntries.indices.reversed() {
                let entry = frozenEntries[index]
                if let look, entry.look != look { continue }
                if let best, entry.text.utf8.count <= best.entry.text.utf8.count { continue }
                if let tail = tailAfterFrozen(in: text, frozenText: entry.text) { best = (index, entry, tail) }
            }
            guard let best else { return nil }
            if promote, best.index < frozenEntries.count - 1 {
                frozenEntries.append(frozenEntries.remove(at: best.index))
            }
            return (best.entry, best.tail)
        }
    }

    private static func storeFrozen(
        look: String, text: String, pieces: [Piece], openFence: Fence?, replacingText: String?
    ) {
        let entry = FrozenPrefix(look: look, text: text, pieces: pieces, openFence: openFence)
        frozenLock.withLock {
            let target =
                frozenEntries.firstIndex(where: { $0.look == look && $0.text == text })
                ?? replacingText.flatMap { old in
                    frozenEntries.firstIndex(where: { $0.look == look && $0.text == old })
                }
            if let target {
                frozenEntries[target] = entry
                if target < frozenEntries.count - 1 {
                    frozenEntries.append(frozenEntries.remove(at: target))
                }
                return
            }
            if frozenEntries.count >= frozenLimit { frozenEntries.removeFirst() }
            frozenEntries.append(entry)
        }
    }

    private static func tailAfterFrozen(in text: Substring, frozenText: String) -> Substring? {
        let count = frozenText.utf8.count
        guard count > 0, text.utf8.count > count, text.utf8.starts(with: frozenText.utf8) else { return nil }
        let tail = text[text.utf8.index(text.startIndex, offsetBy: count)...]
        guard let first = tail.utf8.first, first != 0x20, first != 0x09, first != 0x0D, first != 0x0A,
            !startsItem(tail.utf8)
        else { return nil }
        return tail
    }

    private nonisolated static func stepFence(_ fence: inout Fence?, words: Substring.UTF8View) -> Bool {
        if let open = fence {
            let run = words.prefix { $0 == open.mark }.count
            if run >= open.length, words.dropFirst(run).allSatisfy({ $0 <= 0x20 }) { fence = nil }
            return true
        }
        guard let first = words.first, first == 0x60 || first == 0x7E else { return false }
        let run = words.prefix { $0 == first }.count
        guard run >= 3 else { return false }
        fence = (first, run)
        return true
    }

    private nonisolated static func advanceFence(_ fence: inout Fence?, over utf8: Substring.UTF8View) {
        var start = utf8.startIndex
        while start < utf8.endIndex {
            let end = utf8[start...].firstIndex(of: 0x0A) ?? utf8.endIndex
            let line = utf8[start..<end]
            if let wordsStart = line.firstIndex(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D }) {
                _ = stepFence(&fence, words: line[wordsStart...])
            }
            start = end < utf8.endIndex ? utf8.index(after: end) : end
        }
    }

    private nonisolated static func forEachCut(in text: Substring, _ body: (String.Index) -> Void) {
        let utf8 = text.utf8
        var fence: Fence?
        var closing: [UInt8]?
        var isAfterBlank = false
        var start = utf8.startIndex
        while start < utf8.endIndex {
            let end = utf8[start...].firstIndex(of: 0x0A) ?? utf8.endIndex
            let line = utf8[start..<end]
            guard let wordsStart = line.firstIndex(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D }) else {
                isAfterBlank = true
                start = end < utf8.endIndex ? utf8.index(after: end) : end
                continue
            }
            let words = line[wordsStart...]
            if isAfterBlank, fence == nil, closing == nil, wordsStart == line.startIndex, !startsItem(words) {
                body(start)
            }
            isAfterBlank = false
            if fence != nil {
                _ = stepFence(&fence, words: words)
            } else if let mark = closing {
                if contains(mark, in: words) { closing = nil }
            } else if !stepFence(&fence, words: words),
                let entry = enclosures.first(where: { words.starts(with: $0.opening) }),
                !contains(entry.closing, in: words.dropFirst(entry.opening.count))
            {
                closing = entry.closing
            }
            start = end < utf8.endIndex ? utf8.index(after: end) : end
        }
    }

    private nonisolated static func startsItem(_ words: Substring.UTF8View) -> Bool {
        guard let first = words.first else { return false }
        let digits = words.prefix { $0 >= 0x30 && $0 <= 0x39 }.count
        if digits > 0 {
            let next = words.dropFirst(digits).first
            return digits <= 3 && (next == 0x2E || next == 0x29)
        }
        return first == 0xE2 || ((first == 0x2D || first == 0x2A || first == 0x2B) && words.dropFirst().first == 0x20)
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
    @MainActor var shownFiles: [String] { turnFiles(includeLinks: false) }

    /// Every file its replies embed, inspect, or link to, which a paired device may fetch piece by piece.
    @MainActor var shareableFiles: [String] { turnFiles(includeLinks: true) }

    /// The copy kept of the picture an agent last found at `path`, if any.
    func keptPicture(of path: String) -> String? {
        turns.lazy.flatMap(\.steps).last { $0.keptPicture != nil && $0.originalPicture(in: workspacePath) == path }?
            .keptPicture
    }

    @MainActor
    private func turnFiles(includeLinks: Bool) -> [String] {
        var result: [String] = []
        for turn in turns {
            result.append(contentsOf: OrbitAskMarkdown.files(in: turn.reply))
            result.append(contentsOf: OrbitAskMarkdown.files(in: turn.reasoning))
            for step in turn.steps {
                if let picture = step.picture(in: workspacePath) { result.append(picture) }
            }
            if includeLinks { result.append(contentsOf: OrbitAskMarkdown.linkedFiles(in: turn.reply)) }
        }
        return result
    }
}
