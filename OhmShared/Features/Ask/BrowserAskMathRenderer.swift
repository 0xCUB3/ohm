import SwiftUI
@_spi(Textual) import SwiftUIMath

private final class MathCacheBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// Shared bounded `NSCache` factory with automatic eviction under macOS/iOS memory pressure.
private final class MathCacheRegistry: @unchecked Sendable {
    static let shared = MathCacheRegistry()
    private let lock = NSLock()
    private var evictors: [() -> Void] = []
    private let pressureSource: DispatchSourceMemoryPressure

    private init() {
        pressureSource = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        pressureSource.setEventHandler { [weak self] in self?.evictAll() }
        pressureSource.resume()
    }

    static func make<Value: AnyObject>(countLimit: Int, totalCostLimit: Int) -> NSCache<NSString, Value> {
        let cache = NSCache<NSString, Value>()
        (cache.countLimit, cache.totalCostLimit) = (countLimit, totalCostLimit)
        shared.lock.withLock { shared.evictors.append { [weak cache] in cache?.removeAllObjects() } }
        return cache
    }

    private func evictAll() {
        for evict in lock.withLock({ evictors }) { evict() }
    }
}

/// Shared scanner for LaTeX environment tags (`\begin{...}` / `\end{...}`) and escape-aware brace matching.
private enum LaTeXScanner {
    static func nextEnvironment(
        in text: String, at index: String.Index
    ) -> (isBegin: Bool, name: String, nextIndex: String.Index)? {
        let isBegin = text[index...].hasPrefix("\\begin{")
        guard isBegin || text[index...].hasPrefix("\\end{") else { return nil }
        let start = text.index(index, offsetBy: isBegin ? 7 : 5)
        guard let close = text[start...].firstIndex(of: "}") else { return nil }
        return (isBegin, String(text[start..<close]), text.index(after: close))
    }

    static func endOfBraces(in text: String, from start: String.Index) -> String.Index {
        var (i, depth) = (start, 0)
        while i < text.endIndex {
            let ch = text[i]
            if ch == "\\", text.index(after: i) < text.endIndex {
                i = text.index(i, offsetBy: 2)
                continue
            }
            if ch == "{" {
                depth += 1
            } else if ch == "}" {
                depth -= 1
                if depth == 0 { return text.index(after: i) }
            }
            i = text.index(after: i)
        }
        return text.endIndex
    }

    static func findCommand(_ command: String, in text: String) -> (fullRange: Range<String.Index>, argument: String)? {
        guard let start = text.range(of: command + "{")?.lowerBound else { return nil }
        let open = text.index(start, offsetBy: command.count)
        let fullEnd = endOfBraces(in: text, from: open)
        guard fullEnd > open, text[text.index(before: fullEnd)] == "}" else { return nil }
        return (start..<fullEnd, String(text[text.index(after: open)..<text.index(before: fullEnd)]))
    }

    static func replaceAll(_ command: String, in text: inout String, keepArgument: Bool) {
        while let match = findCommand(command, in: text) {
            text.replaceSubrange(match.fullRange, with: keepArgument ? match.argument : "")
        }
    }

    static func stripOuter(_ open: String, _ close: String, from text: String) -> String? {
        guard text.hasPrefix(open), text.hasSuffix(close) else { return nil }
        return String(text.dropFirst(open.count).dropLast(close.count)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func skipOptionalBrackets(in text: String, from start: String.Index) -> String.Index {
        guard start < text.endIndex, text[start] == "[" else { return start }
        return text[start...].firstIndex(of: "]").map { text.index(after: $0) } ?? text.endIndex
    }

    static func environmentDepthDelta(in text: String) -> Int {
        text.ranges(of: "\\begin{").count - text.ranges(of: "\\end{").count
    }
}

/// Parses Markdown text into blocks including display math (`$$...$$`, `\[...\]`),
/// pipe tables, headings, code fences, and paragraphs, and splits inline paragraphs
/// into Markdown spans and inline LaTeX spans (`$...$`, `\(...\)`).
enum BrowserAskMathParser {
    // MARK: - Types

    enum TableAlignment: Hashable {
        case leading
        case center
        case trailing

        var horizontalAlignment: HorizontalAlignment {
            self == .leading ? .leading : (self == .center ? .center : .trailing)
        }
        var nsAlignment: NSTextAlignment { self == .leading ? .natural : (self == .center ? .center : .right) }
        var textAlignment: TextAlignment { self == .leading ? .leading : (self == .center ? .center : .trailing) }
    }

    enum Block: Hashable {
        case paragraph(String)
        case heading(level: Int, text: String)
        case list([ListItem])
        case code(language: String?, code: String)
        case displayMath(String)
        case table(headers: [String], alignments: [TableAlignment], rows: [[String]])
        /// One after another, which go side by side.
        case pictures([Picture])
        /// What a reply folds away behind a line.
        case details(summary: String, body: String)
        case divider
    }

    /// A picture, video or sound, and the page it is of where the reply says so.
    struct Picture: Hashable {
        let name: String
        let source: String
        var page: String?
    }

    struct ListItem: Hashable {
        enum Marker: Hashable {
            case bullet
            /// As written, such as `3.`.
            case number(String)
            case task(isDone: Bool)
        }

        var marker: Marker
        /// How many lists it is inside of, 0 for an item of the outermost one.
        var depth: Int
        var text: String
        /// A blank line came before it.
        var isLoose = false
    }

    enum InlineSegment: Hashable {
        case markdown(String)
        case math(String, raw: String)
    }

    // MARK: - Static Variables

    private static let bareDisplayEnvs: Set<String> = [
        "equation", "equation*", "align", "align*", "aligned",
        "gather", "gather*", "gathered", "multline", "multline*",
    ]
    private static let taskBoxes: [(String, Bool)] = [("[ ] ", false), ("[x] ", true), ("[X] ", true)]
    private static let bulletMarkers: Set<Substring> = ["-", "*", "+", "•"]
    private static let horizontalRuleChars: Set<Character> = ["-", "*", "_"]
    private static let inlineMathOperators: Set<Character> = Set("\\^_=<>+-/*")

    // MARK: - Actions

    static func isQuoteLine(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return trimmed == ">" || trimmed.hasPrefix("> ")
    }

    /// What `line` shows when it is nothing but pictures, each `![name](file)` or, with its page, `[![name](file)](page)`.
    static func pictures(in line: String) -> [Picture]? {
        guard line.hasPrefix("![") || line.hasPrefix("[![") else { return nil }
        var (rest, found): (Substring, [Picture]) = (line[...], [])
        while !rest.isEmpty {
            guard
                let next = rest.prefixMatch(
                    of: /(\[)?!\[([^\]]*)\]\(\s*<?([^)>\s]+)>?(?:\s+"[^"]*")?\s*\)(?:\]\(\s*<?([^)>\s]+)>?\s*\))?\s*/),
                (next.1 == nil) == (next.4 == nil)
            else { return nil }
            found.append(Picture(name: String(next.2), source: String(next.3), page: next.4.map(String.init)))
            rest = rest[next.range.upperBound...]
        }
        return found
    }

    static func blocks(in text: String) -> [Block] {
        var (result, paragraph) = ([Block](), [Substring]())
        var code: (marker: Character, length: Int, language: String?, lines: [Substring])?
        var mathBlock: (closing: String, lines: [String])?
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var (lineIndex, isAfterBlank, list, listIndents) = (0, false, [ListItem](), [Int]())
        func flushParagraph() {
            if !paragraph.isEmpty { result.append(.paragraph(paragraph.joined(separator: "\n"))) }
            paragraph = []
        }
        func flushList() {
            if !list.isEmpty { result.append(.list(list)) }
            (list, listIndents) = ([], [])
        }
        func flushAll() {
            flushList()
            flushParagraph()
        }
        func addsToList(_ line: Substring) -> Bool {
            let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            let trimmedLine = line.trimmingCharacters(in: .whitespaces)
            guard let item = listItem(trimmedLine) else {
                guard !list.isEmpty, !isAfterBlank || indent >= 2 else { return false }
                list[list.count - 1].text += (isAfterBlank ? "\n\n" : "\n") + trimmedLine
                return true
            }
            if list.isEmpty, case .number(let n) = item.marker, n.dropLast() != "1", !paragraph.isEmpty { return false }
            flushParagraph()
            while let last = listIndents.last, indent < last { listIndents.removeLast() }
            list.append(
                ListItem(
                    marker: item.marker, depth: listIndents.count, text: item.text,
                    isLoose: isAfterBlank && !list.isEmpty))
            listIndents.append(indent + 2)
            return true
        }

        while lineIndex < lines.count {
            let line = lines[lineIndex]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let currentIndex = lineIndex
            lineIndex += 1
            if let openCode = code {
                if let close = codeFenceMarker(in: trimmed), close.character == openCode.marker,
                    close.length >= openCode.length,
                    trimmed.dropFirst(close.length).trimmingCharacters(in: .whitespaces).isEmpty
                {
                    result.append(.code(language: openCode.language, code: openCode.lines.joined(separator: "\n")))
                    code = nil
                } else {
                    code?.lines.append(line)
                }
                continue
            }
            if let openMath = mathBlock {
                if trimmed.hasSuffix(openMath.closing) {
                    let last =
                        openMath.closing.hasPrefix("\\end{")
                        ? trimmed : String(trimmed.dropLast(openMath.closing.count))
                    let body = (openMath.lines + [last]).joined(separator: "\n")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !body.isEmpty { result.append(.displayMath(body)) }
                    mathBlock = nil
                } else {
                    mathBlock?.lines.append(String(line))
                }
                continue
            }
            if let table = parseTable(in: lines, startingAt: currentIndex) {
                flushAll()
                result.append(table.block)
                lineIndex = table.nextIndex
                continue
            }
            if let open = codeFenceMarker(in: trimmed) {
                let info = trimmed.dropFirst(open.length).trimmingCharacters(in: .whitespaces)
                if open.character != "`" || !info.contains("`") {
                    flushAll()
                    code = (open.character, open.length, info.isEmpty ? nil : info, [])
                    continue
                }
            }
            if let pictures = pictures(in: trimmed) {
                flushAll()
                if case .pictures(let before)? = result.last {
                    result[result.count - 1] = .pictures(before + pictures)
                } else {
                    result.append(.pictures(pictures))
                }
            } else if trimmed.hasPrefix("<details"),
                let end = lines[currentIndex...].firstIndex(where: { $0.contains("</details>") })
            {
                flushAll()
                result.append(details(lines[currentIndex...end].joined(separator: "\n")))
                lineIndex = end + 1
            } else if isHorizontalRule(trimmed) {
                flushAll()
                result.append(.divider)
            } else if let closing = trimmed.hasPrefix("$$") ? "$$" : (trimmed.hasPrefix("\\[") ? "\\]" : nil) {
                flushAll()
                let afterOpen = String(trimmed.dropFirst(2))
                let first = afterOpen.trimmingCharacters(in: .whitespaces)
                if let close = afterOpen.range(of: closing), close.upperBound == afterOpen.endIndex {
                    let inner = String(afterOpen[..<close.lowerBound]).trimmingCharacters(in: .whitespaces)
                    if !inner.isEmpty { result.append(.displayMath(inner)) }
                } else if afterOpen.contains(closing), let split = splitInlineDisplayMath(line) {
                    result.append(contentsOf: split)
                } else {
                    mathBlock = (closing, first.isEmpty ? [] : [first])
                }
            } else if let env = LaTeXScanner.nextEnvironment(in: trimmed, at: trimmed.startIndex), env.isBegin,
                bareDisplayEnvs.contains(env.name)
            {
                flushAll()
                let closing = "\\end{\(env.name)}"
                if trimmed.contains(closing) {
                    result.append(.displayMath(trimmed))
                } else {
                    mathBlock = (closing, [trimmed])
                }
            } else if let split = splitInlineDisplayMath(line) {
                flushAll()
                result.append(contentsOf: split)
            } else if trimmed.isEmpty {
                flushParagraph()
                isAfterBlank = true
                continue
            } else if let heading = parseHeading(trimmed) {
                flushAll()
                result.append(.heading(level: heading.level, text: heading.text))
            } else if isQuoteLine(trimmed) {
                flushList()
                if let last = paragraph.last, !isQuoteLine(String(last)) { flushAll() }
                paragraph.append(trimmed[...])
            } else if !addsToList(line) {
                flushList()
                if let last = paragraph.last, isQuoteLine(String(last)) { flushAll() }
                paragraph.append(line)
            }
            isAfterBlank = false
        }

        if let openCode = code {
            result.append(.code(language: openCode.language, code: openCode.lines.joined(separator: "\n")))
        }
        if let openMath = mathBlock, !openMath.lines.isEmpty {
            flushList()
            paragraph.append(openMath.lines.joined(separator: "\n")[...])
        }
        flushAll()
        return result
    }

    static func inlineSegments(in text: String) -> [InlineSegment] {
        var (segments, buffer, chars, i) = ([InlineSegment](), "", Array(text), 0)
        func flush() {
            if !buffer.isEmpty { segments.append(.markdown(buffer)) }
            buffer = ""
        }
        while i < chars.count {
            let ch = chars[i]
            if ch == "`" {
                i = appendCodeSpan(in: chars, from: i, to: &buffer)
                continue
            }
            if ch == "\\", i + 1 < chars.count {
                if chars[i + 1] == "(",
                    let closeIdx = findClosingPair(
                        in: chars, from: i + 2, first: "\\", second: ")", stopAtNewline: true)
                {
                    let inner = String(chars[(i + 2)..<closeIdx]).trimmingCharacters(in: .whitespaces)
                    if !inner.isEmpty {
                        flush()
                        segments.append(.math(inner, raw: String(chars[i..<(closeIdx + 2)])))
                        i = closeIdx + 2
                        continue
                    }
                } else if chars[i + 1] == "$" {
                    buffer.append("$")
                    i += 2
                    continue
                }
            } else if ch == "$", i + 1 < chars.count, chars[i + 1] != "$",
                let closeIdx = findClosingDollarMath(in: chars, from: i + 1)
            {
                let inner = String(chars[(i + 1)..<closeIdx])
                if !inner.isEmpty, isLikelyInlineMath(inner) {
                    flush()
                    segments.append(.math(inner, raw: String(chars[i...closeIdx])))
                    i = closeIdx + 1
                    continue
                }
            }
            buffer.append(ch)
            i += 1
        }
        flush()
        return segments
    }

    private static func runLength(of target: Character, in chars: [Character], from start: Int) -> Int {
        var idx = start
        while idx < chars.count, chars[idx] == target { idx += 1 }
        return idx - start
    }

    private static func appendCodeSpan(
        in chars: [Character], from start: Int, to out: inout String, requireClosed: Bool = false
    ) -> Int {
        let ticks = runLength(of: "`", in: chars, from: start)
        var (i, isClosed) = (start + ticks, false)
        while i < chars.count {
            let run = runLength(of: "`", in: chars, from: i)
            i += max(1, run)
            if run == ticks {
                isClosed = true
                break
            }
        }
        let end = (!requireClosed || isClosed) ? i : start + ticks
        out.append(contentsOf: chars[start..<end])
        return end
    }

    private static func details(_ html: String) -> Block {
        let summary = html.firstMatch(of: /<summary[^>]*>([\s\S]*?)<\/summary>/)
        let body = (summary.map { String(html[$0.range.upperBound...]) } ?? html)
            .replacing(/<\/?details[^>]*>/, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        let title = summary?.1.replacing(/<[^>]+>/, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        return .details(summary: title ?? String(localized: "Details"), body: body)
    }

    private static func codeFenceMarker(in trimmed: String) -> (character: Character, length: Int)? {
        guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
        let length = trimmed.prefix { $0 == first }.count
        return length >= 3 ? (first, length) : nil
    }

    private static func listItem(_ trimmed: String) -> (marker: ListItem.Marker, text: String)? {
        guard let space = trimmed.firstIndex(of: " ") else { return nil }
        let marker = trimmed[..<space]
        let text = trimmed[space...].trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        if bulletMarkers.contains(marker) {
            for (box, isDone) in taskBoxes where text.hasPrefix(box) {
                return (.task(isDone: isDone), String(text.dropFirst(box.count)))
            }
            return (.bullet, text)
        }
        guard marker.count <= 4, marker.hasSuffix(".") || marker.hasSuffix(")"), !marker.dropLast().isEmpty,
            marker.dropLast().allSatisfy({ $0.isASCII && $0.isNumber })
        else { return nil }
        return (.number(String(marker)), text)
    }

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        var (first, count): (Character?, Int) = (nil, 0)
        for ch in trimmed where !ch.isWhitespace {
            if let expected = first {
                guard ch == expected else { return false }
            } else {
                guard horizontalRuleChars.contains(ch) else { return false }
                first = ch
            }
            count += 1
        }
        return count >= 3
    }

    private static func parseHeading(_ trimmed: String) -> (level: Int, text: String)? {
        let hashes = trimmed.prefix { $0 == "#" }
        guard !hashes.isEmpty, hashes.count <= 6 else { return nil }
        let rest = trimmed.dropFirst(hashes.count)
        guard rest.first == " " || rest.first == "\t" else { return nil }
        let title = rest.trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? nil : (hashes.count, title)
    }

    /// Splits a paragraph line containing inline display math (`$$...$$` or `\[...\]`) outside code spans.
    private static func splitInlineDisplayMath(_ line: Substring) -> [Block]? {
        guard line.contains("$$") || line.contains("\\[") else { return nil }
        var (blocks, buffer, chars, i, found) = ([Block](), "", Array(line), 0, false)
        func flush() {
            let trimmed = buffer.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { blocks.append(.paragraph(trimmed)) }
            buffer = ""
        }
        while i < chars.count {
            if chars[i] == "`" {
                i = appendCodeSpan(in: chars, from: i, to: &buffer)
                continue
            }
            let isDollar = i + 1 < chars.count && chars[i] == "$" && chars[i + 1] == "$"
            let isBracket = i + 1 < chars.count && chars[i] == "\\" && chars[i + 1] == "["
            if isDollar || isBracket {
                let (c0, c1): (Character, Character) = isDollar ? ("$", "$") : ("\\", "]")
                if let closeIdx = findClosingPair(in: chars, from: i + 2, first: c0, second: c1, stopAtNewline: false) {
                    let inner = String(chars[(i + 2)..<closeIdx]).trimmingCharacters(in: .whitespaces)
                    if !inner.isEmpty {
                        flush()
                        blocks.append(.displayMath(inner))
                        found = true
                        i = closeIdx + 2
                        continue
                    }
                }
            }
            buffer.append(chars[i])
            i += 1
        }
        guard found else { return nil }
        flush()
        return blocks
    }

    private static func parseTable(
        in lines: [Substring], startingAt startIndex: Int
    ) -> (block: Block, nextIndex: Int)? {
        guard startIndex + 2 < lines.count,
            let headers = splitTableCells(lines[startIndex]), !headers.isEmpty,
            let alignments = parseTableAlignments(lines[startIndex + 1]), alignments.count == headers.count
        else { return nil }
        var (rows, idx) = ([[String]](), startIndex + 2)
        while idx < lines.count {
            let trimmed = lines[idx].trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, trimmed.contains("|"), let cells = splitTableCells(lines[idx]) else { break }
            rows.append(
                Array(cells.prefix(headers.count)) + repeatElement("", count: max(0, headers.count - cells.count)))
            idx += 1
        }
        return rows.isEmpty ? nil : (.table(headers: headers, alignments: alignments, rows: rows), idx)
    }

    private static func splitTableCells(_ line: Substring) -> [String]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|") else { return nil }
        var (cells, current, chars, i) = ([String](), "", Array(trimmed), 0)
        while i < chars.count {
            if chars[i] == "`" {
                i = appendCodeSpan(in: chars, from: i, to: &current, requireClosed: true)
            } else if chars[i] == "$", i + 1 < chars.count, chars[i + 1] != "$",
                let close = findClosingDollarMath(in: chars, from: i + 1)
            {
                current.append(contentsOf: chars[i...close])
                i = close + 1
            } else if chars[i] == "\\", i + 1 < chars.count, chars[i + 1] == "|" {
                current.append("|")
                i += 2
            } else if chars[i] == "|" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
                i += 1
            } else {
                current.append(chars[i])
                i += 1
            }
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        if trimmed.hasPrefix("|"), !cells.isEmpty { cells.removeFirst() }
        if trimmed.hasSuffix("|"), !trimmed.hasSuffix("\\|"), !cells.isEmpty { cells.removeLast() }
        return cells.isEmpty ? nil : cells
    }

    private static func parseTableAlignments(_ line: Substring) -> [TableAlignment]? {
        guard let cells = splitTableCells(line), !cells.isEmpty else { return nil }
        var alignments: [TableAlignment] = []
        alignments.reserveCapacity(cells.count)
        for cell in cells {
            let t = cell.trimmingCharacters(in: .whitespaces)
            let (lead, trail) = (t.hasPrefix(":"), t.hasSuffix(":"))
            let core = t.dropFirst(lead ? 1 : 0).dropLast(trail && t.count > (lead ? 1 : 0) ? 1 : 0)
            guard !core.isEmpty, core.allSatisfy({ $0 == "-" }) else { return nil }
            alignments.append(lead && trail ? .center : (trail ? .trailing : .leading))
        }
        return alignments
    }

    private static func findClosingPair(
        in chars: [Character], from start: Int, first: Character, second: Character, stopAtNewline: Bool
    ) -> Int? {
        for j in start..<max(start, chars.count - 1) {
            if stopAtNewline && chars[j] == "\n" { return nil }
            if chars[j] == first, chars[j + 1] == second { return j }
        }
        return nil
    }

    private static func findClosingDollarMath(in chars: [Character], from start: Int) -> Int? {
        guard start < chars.count, !chars[start].isWhitespace else { return nil }
        var j = start
        while j < chars.count, chars[j] != "\n" {
            if chars[j] == "\\", j + 1 < chars.count {
                j += 2
                continue
            }
            if chars[j] == "$" {
                return (j > start && !chars[j - 1].isWhitespace && (j + 1 >= chars.count || !chars[j + 1].isNumber))
                    ? j : nil
            }
            j += 1
        }
        return nil
    }

    /// Distinguishes `$0 < c < 1$` or `$M$` from currency pairs like `$5 and $10`.
    private static func isLikelyInlineMath(_ inner: String) -> Bool {
        guard let first = inner.first, first.isNumber, inner.split(separator: " ").count >= 2 else { return true }
        return inner.contains { inlineMathOperators.contains($0) }
    }
}

/// Native CoreGraphics/Latin Modern Math display equation block that caches parsed lines,
/// stacks wide comma/quad-separated equations, and fades horizontal overflow when needed.
struct BrowserAskDisplayMathBlock: View {
    // MARK: - Types

    struct RenderLine {
        let expr: String
        let width: CGFloat
    }

    struct DisplayDecorations {
        let body: String
        let isBoxed: Bool
        let tag: String?
    }

    private struct MeasuredLines {
        let whole: RenderLine?
        let stacked: [RenderLine]?
        let fallback: [RenderLine]
    }

    // MARK: - Static Variables

    private static let linesCache: NSCache<NSString, MathCacheBox<MeasuredLines>> = MathCacheRegistry.make(
        countLimit: 512, totalCostLimit: 2 * 1_024 * 1_024)
    private static let unwrappedEnvTags: [(open: String, close: String)] = [
        "equation*", "equation", "multline*", "multline",
    ].map { ("\\begin{\($0)}", "\\end{\($0)}") }
    private static let envAliasPairs: [(from: String, to: String)] = [
        ("align*", "aligned"), ("align", "aligned"), ("gather*", "gather"),
        ("gathered", "gather"), ("dcases", "cases"), ("rcases", "cases"),
    ].flatMap { [("\\begin{\($0.0)}", "\\begin{\($0.1)}"), ("\\end{\($0.0)}", "\\end{\($0.1)}")] }
    /// What SwiftUIMath typesets in place of each macro it doesn't know, by the macro's whole name.
    private static let macroAliases: [Substring: String] = [
        "varnothing": #"\emptyset"#, "smallsetminus": #"\setminus"#,
        "dots": #"\ldots"#, "dotsc": #"\ldots"#, "dotso": #"\ldots"#,
        "dotsb": #"\cdots"#, "dotsm": #"\cdots"#, "dotsi": #"\cdots"#,
        "iff": #"\Longleftrightarrow"#, "impliedby": #"\Longleftarrow"#,
        "coloneqq": ":=", "eqqcolon": "=:", "leqslant": #"\leq"#, "geqslant": #"\geq"#,
        "subsetneq": #"\subset"#, "supsetneq": #"\supset"#,
        "nsubseteq": #"\not\subseteq"#, "nsupseteq": #"\not\supseteq"#,
        "nmid": #"\text{∤}"#, "colon": ":", "lesssim": #"\text{≲}"#, "gtrsim": #"\text{≳}"#,
        "triangleq": #"\text{≜}"#, "rtimes": #"\text{⋊}"#, "ltimes": #"\text{⋉}"#,
        "checkmark": #"\text{✓}"#,
        "longmapsto": #"\mapsto"#, "hookrightarrow": #"\rightarrow"#, "twoheadrightarrow": #"\rightarrow"#,
        "rightharpoonup": #"\rightarrow"#, "therefore": #"\text{∴}"#, "because": #"\text{∵}"#,
        "blacksquare": #"\square"#, "qed": #"\square"#, "dbinom": #"\binom"#, "tbinom": #"\binom"#,
        "operatorname": #"\mathrm"#, "operatorname*": #"\mathrm"#, "boldsymbol": #"\bm"#,
        "mathbbm": #"\mathbb"#, "mathscr": #"\mathcal"#, "lvert": "|", "rvert": "|", "lVert": #"\|"#, "rVert": #"\|"#,
        // The space TeX sets around a binary operator, and not `\,`, whose comma would split a wide equation.
        "bmod": #"\>\mathrm{mod}\>"#, "notag": "", "nonumber": "",
    ]
    private static let commaSeparators = [
        ",\\qquad", ", \\qquad", ",\\quad", ", \\quad", ",\\;", ", \\;",
        ",\\:", ", \\:", ",\\ ", ", \\ ", ",~", ", ~",
    ]
    private static let bareQuadSeparators = ["\\qquad", "\\quad"]
    private static let matrixEnvs: Set<String> = [
        "matrix", "pmatrix", "bmatrix", "Bmatrix", "vmatrix", "Vmatrix", "smallmatrix", "array", "cases",
    ]
    private static var overflowMask: some View {
        HStack(spacing: 0) {
            Rectangle()
            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 24)
        }
    }

    // MARK: - Variables

    let latex: String
    var fontSize: CGFloat = 15
    @State private var containerWidth: CGFloat = 480

    // MARK: - Actions

    var body: some View {
        let font = Math.Font(name: .latinModern, size: fontSize)
        let availableWidth = max(220, containerWidth - 2)
        let prepared = Self.extractDisplayDecorations(latex)
        let lines = Self.renderableLines(from: prepared.body, font: font, maxWidth: availableWidth)
        Group {
            if !lines.isEmpty {
                VStack(alignment: .center, spacing: 6) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                        HStack(alignment: .center, spacing: 12) {
                            if line.width > availableWidth {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    equation(line.expr, font: font, isBoxed: prepared.isBoxed).padding(.trailing, 28)
                                }
                                .defaultScrollAnchor(.leading).mask { Self.overflowMask }
                            } else {
                                equation(line.expr, font: font, isBoxed: prepared.isBoxed)
                                    .frame(maxWidth: .infinity).allowsHitTesting(false)
                            }
                            if let tag = prepared.tag, index == lines.count - 1 {
                                Text(verbatim: "(\(tag))").font(.system(size: max(11, fontSize - 2)))
                                    .foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                    }
                }
                .padding(.vertical, 6).frame(maxWidth: .infinity).accessibilityLabel(Text(verbatim: latex))
                .contextMenu {
                    Button("Copy LaTeX", systemImage: "doc.on.doc") { OrbitAskMarkdownView.copyString(latex) }
                        .labelStyle(.titleAndIcon)
                }
            } else {
                Text(verbatim: latex).font(.caption.monospaced()).foregroundStyle(.primary).textSelection(.enabled)
            }
        }
        .onGeometryChange(
            for: CGFloat.self, of: { $0.size.width },
            action: { if $0 > 40, abs(containerWidth - $0) > 2 { containerWidth = $0 } })
    }

    private func equation(_ latex: String, font: Math.Font, isBoxed: Bool) -> some View {
        Math(Self.unbroken(#"\displaystyle "# + latex))
            .mathTypesettingStyle(.display).mathFont(font).mathRenderingMode(.multicolor)
            .padding(.vertical, isBoxed ? 8 : 2).padding(.horizontal, isBoxed ? 10 : 0)
            .overlay {
                if isBoxed {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(.secondary.opacity(0.6), lineWidth: 1)
                }
            }
    }

    /// `formula` in one piece so pixel-rounded widths never break it across lines.
    static func unbroken(_ formula: String) -> String { #"\begin{matrix}"# + formula + #"\end{matrix}"# }

    /// Extracts an outer `\boxed{...}` frame and optional `\tag{...}` label.
    static func extractDisplayDecorations(_ raw: String) -> DisplayDecorations {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var tag: String?
        if let tagRange = LaTeXScanner.findCommand("\\tag", in: text) {
            tag = tagRange.argument.trimmingCharacters(in: .whitespacesAndNewlines)
            text.removeSubrange(tagRange.fullRange)
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var isBoxed = false
        if text.hasPrefix("\\boxed{"), let boxedRange = LaTeXScanner.findCommand("\\boxed", in: text),
            boxedRange.fullRange == text.startIndex..<text.endIndex
        {
            isBoxed = true
            text = boxedRange.argument.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return DisplayDecorations(body: text, isBoxed: isBoxed, tag: tag)
    }

    /// Tries rendering `raw` whole first; if it overflows `maxWidth`, stacks top-level separators.
    static func renderableLines(from raw: String, font: Math.Font, maxWidth: CGFloat) -> [RenderLine] {
        let key = "\(font.size)|\(raw)" as NSString
        let entry: MeasuredLines
        if let cached = linesCache.object(forKey: key) {
            entry = cached.value
        } else {
            let prepared = prepareForSwiftUIMath(normalize(raw))
            let bounds = Math.typographicBounds(for: prepared, fitting: .unspecified, font: font, style: .display)
            if bounds.width > 0.5, bounds.size.height > 0.5 {
                let stackedPieces = splitTopLevelQuadSeparators(prepared)
                entry = MeasuredLines(
                    whole: RenderLine(expr: prepared, width: bounds.width),
                    stacked: stackedPieces.count > 1 ? measured(stackedPieces, font: font) : nil, fallback: [])
            } else {
                let unwrapped = unwrapAlignedEnvironment(prepared)
                let fallback = measured(splitTopLevelEquations(unwrapped), font: font) ?? []
                entry = MeasuredLines(whole: nil, stacked: nil, fallback: fallback)
            }
            linesCache.setObject(MathCacheBox(entry), forKey: key, cost: max(1, raw.utf8.count * 2 + 64))
        }
        guard let whole = entry.whole else { return entry.fallback }
        return whole.width > maxWidth ? (entry.stacked ?? [whole]) : [whole]
    }

    /// Translates KaTeX/AMS environments and macros into equivalents SwiftUIMath typesets natively.
    static func prepareForSwiftUIMath(_ raw: String) -> String {
        var out = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for (open, close) in unwrappedEnvTags {
            if let inner = LaTeXScanner.stripOuter(open, close, from: out) { out = inner }
        }
        for (from, to) in envAliasPairs { out = out.replacingOccurrences(of: from, with: to) }
        out = convertArrayEnvironmentsToMatrix(out)
        out = replaceMacros(in: out)
        LaTeXScanner.replaceAll("\\boxed", in: &out, keepArgument: true)
        LaTeXScanner.replaceAll("\\underbrace", in: &out, keepArgument: true)
        LaTeXScanner.replaceAll("\\overbrace", in: &out, keepArgument: true)
        LaTeXScanner.replaceAll("\\tag", in: &out, keepArgument: false)
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Reads one command at a time, so neither a longer name such as `\bigcup` nor the text after a `\\` is taken for a
    /// macro. A delimiter's size goes and the delimiter stays, except for `.`, which stands for none.
    private static func replaceMacros(in text: String) -> String {
        text.replacing(
            /\\(?:(?<size>(?:[bB]igg?[lrm]?|middle)(?![A-Za-z])(?:\s*\.)?)|(?<name>operatorname\*|[A-Za-z]+)|(?<colon>:)|.)/
        ) { command in
            if command.size != nil { return "" }
            if command.colon != nil { return #"\>"# }
            return command.name.flatMap { macroAliases[$0] } ?? String(command.0)
        }
    }

    /// Splits a wide equation on top-level spacing/comma separators outside environments and delimiters.
    static func splitTopLevelQuadSeparators(_ text: String) -> [String] {
        var (parts, current, i) = ([String](), "", text.startIndex)
        var (envDepth, braceDepth, parenDepth) = (0, 0, 0)
        func splitIfEquations(at nextIdx: String.Index) -> Bool {
            let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
            let remainder = text[nextIdx...].trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.contains("="), remainder.contains("=") else { return false }
            parts.append(trimmed)
            current = ""
            i = nextIdx
            return true
        }
        while i < text.endIndex {
            if let env = LaTeXScanner.nextEnvironment(in: text, at: i) {
                envDepth = env.isBegin ? envDepth + 1 : max(0, envDepth - 1)
                current.append(contentsOf: text[i..<env.nextIndex])
                i = env.nextIndex
                continue
            }
            let ch = text[i]
            switch ch {
            case "{": braceDepth += 1
            case "}": braceDepth = max(0, braceDepth - 1)
            case "(", "[": parenDepth += 1
            case ")", "]": parenDepth = max(0, parenDepth - 1)
            default: break
            }
            if envDepth == 0, braceDepth == 0, parenDepth == 0 {
                if let sep = commaSeparators.first(where: { text[i...].hasPrefix($0) }) {
                    let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { parts.append(trimmed) }
                    current = ""
                    i = text.index(i, offsetBy: sep.count)
                    continue
                }
                if let sep = bareQuadSeparators.first(where: { text[i...].hasPrefix($0) }),
                    splitIfEquations(at: text.index(i, offsetBy: sep.count))
                {
                    continue
                }
                if ch == "," {
                    let nextIdx = text.index(after: i)
                    if nextIdx < text.endIndex, text[nextIdx].isWhitespace, splitIfEquations(at: nextIdx) { continue }
                }
            }
            current.append(ch)
            i = text.index(after: i)
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { parts.append(tail) }
        return parts
    }

    static func normalize(_ s: String) -> String {
        var out = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if out.hasSuffix("\\\\") { out = String(out.dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines) }
        return wrapMatrixCellLeadingUnaryMinus(out)
    }

    private static func measured(_ pieces: [String], font: Math.Font) -> [RenderLine]? {
        let lines = pieces.compactMap { piece -> RenderLine? in
            let cleaned = prepareForSwiftUIMath(normalize(piece))
            let bounds = Math.typographicBounds(for: cleaned, fitting: .unspecified, font: font, style: .display)
            return bounds.width > 0.5 && bounds.size.height > 0.5 ? RenderLine(expr: cleaned, width: bounds.width) : nil
        }
        return lines.count == pieces.count ? lines : nil
    }

    private static func unwrapAlignedEnvironment(_ text: String) -> String {
        guard let inner = LaTeXScanner.stripOuter("\\begin{aligned}", "\\end{aligned}", from: text) else {
            return text
        }
        return inner.replacingOccurrences(of: "&=", with: "=").replacingOccurrences(of: "&", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func convertArrayEnvironmentsToMatrix(_ text: String) -> String {
        guard text.contains("\\begin{array}") else { return text }
        var (out, i) = ("", text.startIndex)
        out.reserveCapacity(text.count)
        while i < text.endIndex {
            if let env = LaTeXScanner.nextEnvironment(in: text, at: i), env.name == "array" {
                out.append(env.isBegin ? "\\begin{matrix}" : "\\end{matrix}")
                i = env.nextIndex
                if env.isBegin {
                    while i < text.endIndex, text[i].isWhitespace { i = text.index(after: i) }
                    if i < text.endIndex, text[i] == "{" { i = LaTeXScanner.endOfBraces(in: text, from: i) }
                }
            } else {
                out.append(text[i])
                i = text.index(after: i)
            }
        }
        return out
    }

    /// Wraps cell-leading `-` inside matrix/array environments as `{-}` for tight unary spacing.
    private static func wrapMatrixCellLeadingUnaryMinus(_ text: String) -> String {
        guard text.contains("\\begin{"), text.contains("-") else { return text }
        var (out, i, matrixDepth, atCellStart) = ("", text.startIndex, 0, false)
        out.reserveCapacity(text.count + 16)
        while i < text.endIndex {
            if let env = LaTeXScanner.nextEnvironment(in: text, at: i) {
                out.append(contentsOf: text[i..<env.nextIndex])
                i = env.nextIndex
                if matrixEnvs.contains(env.name) {
                    if env.isBegin {
                        matrixDepth += 1
                        if env.name == "array", i < text.endIndex, text[i] == "{" {
                            let end = LaTeXScanner.endOfBraces(in: text, from: i)
                            out.append(contentsOf: text[i..<end])
                            i = end
                        }
                        atCellStart = true
                    } else {
                        matrixDepth = max(0, matrixDepth - 1)
                        atCellStart = false
                    }
                }
                continue
            }
            if matrixDepth > 0 {
                if text[i...].hasPrefix("\\\\") {
                    let end = LaTeXScanner.skipOptionalBrackets(in: text, from: text.index(i, offsetBy: 2))
                    out.append(contentsOf: text[i..<end])
                    i = end
                    atCellStart = true
                    continue
                }
                let ch = text[i]
                if atCellStart && ch == "-" { out.append("{-}") } else { out.append(ch) }
                atCellStart = ch == "&" || (atCellStart && ch.isWhitespace)
            } else {
                out.append(text[i])
            }
            i = text.index(after: i)
        }
        return out
    }

    private static func splitTopLevelEquations(_ text: String) -> [String] {
        var (result, current, envDepth) = ([String](), "", 0)
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            current = current.isEmpty ? trimmed : "\(current) \(trimmed)"
            envDepth = max(0, envDepth + LaTeXScanner.environmentDepthDelta(in: trimmed))
            if envDepth == 0 {
                let piece = (current.hasSuffix("\\\\") ? String(current.dropLast(2)) : current)
                    .trimmingCharacters(in: .whitespaces)
                if !piece.isEmpty { result.append(piece) }
                current = ""
            }
        }
        let tail = current.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { result.append(tail) }
        return result
    }
}

/// Renders a paragraph containing mixed Markdown and inline LaTeX (`$...$`, `\(...\)`)
/// as one wrapping SwiftUI `Text`, caching parsed runs and measured formulas under a bounded memory budget.
struct BrowserAskRichParagraph: View {
    // MARK: - Types

    enum InlineRun: Equatable {
        case attributed(AttributedString)
        case math(latex: String, raw: String, link: URL?)
    }

    // MARK: - Static Variables

    private static let superscriptDigits = Array("⁰¹²³⁴⁵⁶⁷⁸⁹")
    private static let runsCache: NSCache<NSString, MathCacheBox<[InlineRun]>> = MathCacheRegistry.make(
        countLimit: 512, totalCostLimit: 4 * 1_024 * 1_024)

    // MARK: - Variables

    let text: String
    var font: Font = .system(size: 13.5)
    var mathFontSize: CGFloat = 14
    var isMuted: Bool = false
    @Environment(\.ohmAccent) private var ohmAccent

    // MARK: - Actions

    static func inlineMarkdown(_ text: String) -> AttributedString {
        guard
            let parsed = try? AttributedString(
                markdown: raisingNotes(in: text),
                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        else { return AttributedString(text) }
        return parsed
    }

    static func linkedMathFallback(latex: String, raw: String, link: URL) -> AttributedString {
        var attributed = AttributedString(latex.isEmpty ? raw : latex)
        attributed.link = link
        return attributed
    }

    /// Parses the entire paragraph once so bold, italic, strikethrough, code, and links stay intact across math spans.
    static func inlineRuns(in text: String) -> [InlineRun] {
        let key = text as NSString
        if let hit = runsCache.object(forKey: key) { return hit.value }
        let segments = BrowserAskMathParser.inlineSegments(in: text)
        let runs: [InlineRun] =
            segments.contains { if case .math = $0 { true } else { false } }
            ? mergeInlineMath(segments, source: text) : [.attributed(inlineMarkdown(text))]
        runsCache.setObject(MathCacheBox(runs), forKey: key, cost: max(1, text.utf8.count * 2 + 64))
        return runs
    }

    var body: some View {
        let runs = Self.inlineRuns(in: text)
        if runs.count == 1, case .attributed(let attributed) = runs[0] {
            let composed = composedText(attributed)
            styledParagraph(composed.text, hasCode: composed.hasCode)
                .font(font).foregroundStyle(isMuted ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
        } else if runs.count == 1, case .math(let latex, let raw, let url?) = runs[0] {
            Link(destination: url) {
                mathText(latex: latex, raw: raw).modifier(BrowserAskInlineMathOverlay(color: ohmAccent))
            }
            .font(font).fixedSize(horizontal: false, vertical: true)
        } else {
            let composed = composedRuns(runs)
            styledParagraph(composed.text, hasCode: composed.hasCode)
                .modifier(BrowserAskInlineMathOverlay(color: isMuted ? .secondary : .primary))
                .font(font).foregroundStyle(isMuted ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func styledParagraph(_ content: Text, hasCode: Bool) -> some View {
        if hasCode { content.textRenderer(OrbitInlineCodeRenderer()) } else { content }
    }

    private func composedRuns(_ runs: [InlineRun]) -> (text: Text, hasCode: Bool) {
        var pieces: [Text] = []
        var hasCode = false
        for run in runs {
            switch run {
            case .attributed(let attributed):
                let composed = composedText(attributed)
                if composed.hasCode { hasCode = true }
                pieces.append(composed.text)
            case .math(let latex, let raw, let url):
                pieces.append(
                    url.map { Text(Self.linkedMathFallback(latex: latex, raw: raw, link: $0)) }
                        ?? mathText(latex: latex, raw: raw))
            }
        }
        return (join(pieces), hasCode)
    }

    private func composedText(_ attributed: AttributedString) -> (text: Text, hasCode: Bool) {
        let hasCode = attributed.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true }
        guard hasCode else { return (Text(attributed), false) }
        var pieces: [Text] = []
        var drewPill = false
        for run in attributed.runs {
            var segment = AttributedString(attributed[run.range])
            if run.inlinePresentationIntent?.contains(.code) == true {
                segment.font = .system(size: mathFontSize * 0.88, design: .monospaced)
                let isBlank = segment.characters.allSatisfy(\.isWhitespace)
                if !isBlank { drewPill = true }
                pieces.append(isBlank ? Text(segment) : Text(segment).customAttribute(OrbitInlineCodeAttribute()))
            } else {
                pieces.append(Text(segment))
            }
        }
        return (join(pieces), drewPill)
    }

    private func join(_ pieces: [Text]) -> Text {
        guard let first = pieces.first else { return Text(verbatim: "") }
        return pieces.dropFirst().reduce(first) { Text("\($0)\($1)") }
    }

    private func mathText(latex: String, raw: String) -> Text {
        BrowserAskInlineFormula(latex, fontSize: mathFontSize)?.room ?? Text(verbatim: raw)
    }

    private static func raisingNotes(in text: String) -> String {
        guard text.contains("[^") else { return text }
        func raised(_ number: Substring) -> String {
            String(number.map { superscriptDigits[$0.wholeNumberValue ?? 0] })
        }
        return text.components(separatedBy: "`").enumerated().map { index, part in
            guard index.isMultiple(of: 2) else { return part }
            return part.replacing(/(?m)^\[\^([0-9]{1,3})\]:[ \t]*/) { raised($0.1) + " " }
                .replacing(/\[\^([0-9]{1,3})\]/) { raised($0.1) }
        }.joined(separator: "`")
    }

    private static func mergeInlineMath(
        _ segments: [BrowserAskMathParser.InlineSegment], source: String
    ) -> [InlineRun] {
        // Skip building a scalar set unless the source actually contains Private Use Area characters.
        let hasPUA = source.unicodeScalars.contains { (0xE000...0xF8FF).contains($0.value) }
        let existing = hasPUA ? Set(source.unicodeScalars) : []
        var (nextScalar, placeholders, combined): (UInt32, [Unicode.Scalar: (latex: String, raw: String)], String) = (
            0xE000, [:], ""
        )
        combined.reserveCapacity(source.count)
        for segment in segments {
            switch segment {
            case .markdown(let md): combined.append(md)
            case .math(let latex, let raw):
                var allocated = false
                while nextScalar <= 0xF8FF {
                    defer { nextScalar += 1 }
                    if let scalar = Unicode.Scalar(nextScalar), !existing.contains(scalar) {
                        placeholders[scalar] = (latex, raw)
                        combined.unicodeScalars.append(scalar)
                        allocated = true
                        break
                    }
                }
                if !allocated { combined.append(raw) }
            }
        }
        let parsed = inlineMarkdown(combined)
        let scalars = parsed.unicodeScalars
        var runs: [InlineRun] = []
        for run in parsed.runs {
            var (chunkStart, cursor) = (run.range.lowerBound, run.range.lowerBound)
            func flush(_ end: AttributedString.Index) {
                guard chunkStart < end else { return }
                let slice = String(String.UnicodeScalarView(scalars[chunkStart..<end]))
                runs.append(.attributed(AttributedString(slice, attributes: run.attributes)))
            }
            while cursor < run.range.upperBound {
                if let math = placeholders[scalars[cursor]] {
                    flush(cursor)
                    runs.append(.math(latex: math.latex, raw: math.raw, link: run.link))
                    cursor = scalars.index(after: cursor)
                    chunkStart = cursor
                } else {
                    cursor = scalars.index(after: cursor)
                }
            }
            flush(run.range.upperBound)
        }
        return runs
    }
}

private struct OrbitInlineCodeAttribute: TextAttribute {}

private struct OrbitInlineCodeRenderer: TextRenderer {
    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        let fill = Color.primary.opacity(0.08)
        for line in layout {
            for run in line where run[OrbitInlineCodeAttribute.self] != nil {
                let rect = run.typographicBounds.rect
                guard rect.width > 0.5, rect.height > 0.5 else { continue }
                ctx.fill(
                    RoundedRectangle(cornerRadius: 4, style: .continuous).path(in: rect.insetBy(dx: -2, dy: -1)),
                    with: .color(fill))
            }
            for run in line {
                ctx.draw(run)
            }
        }
    }
}

/// A formula within a sentence. Measurements are cached in a bounded `NSCache` so scrolling never re-parses LaTeX.
struct BrowserAskInlineFormula: TextAttribute {
    // MARK: - Static Variables

    nonisolated(unsafe) private static let cache: NSCache<NSString, MathCacheBox<BrowserAskInlineFormula>> =
        MathCacheRegistry.make(countLimit: 1_024, totalCostLimit: 2 * 1_024 * 1_024)

    // MARK: - Variables

    let latex: String
    let font: Math.Font
    let size: CGSize
    let descent: CGFloat

    var room: Text { Text(Image(size: size) { _ in }).baselineOffset(-descent).customAttribute(self) }

    // MARK: - Initializers

    init?(_ raw: String, fontSize: CGFloat) {
        let key = "\(fontSize)|\(raw)" as NSString
        if let hit = Self.cache.object(forKey: key) {
            self = hit.value
            return
        }
        let formula = BrowserAskDisplayMathBlock.prepareForSwiftUIMath(BrowserAskDisplayMathBlock.normalize(raw))
        let wrapped = BrowserAskDisplayMathBlock.unbroken(formula)
        let mathFont = Math.Font(name: .latinModern, size: fontSize)
        let bounds = Math.typographicBounds(for: wrapped, fitting: .unspecified, font: mathFont, style: .text)
        guard bounds.width > 0.5, bounds.size.height > 0.5 else { return nil }
        let bare = Math.typographicBounds(for: formula, fitting: .unspecified, font: mathFont, style: .text)
        (latex, font, size) = (wrapped, mathFont, CGSize(width: bounds.width + 2, height: bounds.size.height))
        descent = bare.descent + (bounds.size.height - bare.size.height) / 2
        Self.cache.setObject(MathCacheBox(self), forKey: key, cost: max(1, wrapped.utf8.count + 64))
    }
}

private struct BrowserAskInlineMathOverlay: ViewModifier {
    // MARK: - Types

    private struct Placed: Identifiable {
        let id: Int
        let formula: BrowserAskInlineFormula
        let center: CGPoint
    }

    // MARK: - Variables

    let color: Color

    // MARK: - Actions

    func body(content: Content) -> some View {
        content.overlayPreferenceValue(Text.LayoutKey.self) { layouts in
            GeometryReader { proxy in
                ForEach(Self.placed(in: layouts, proxy)) { item in
                    Math(item.formula.latex)
                        .mathTypesettingStyle(.text).mathFont(item.formula.font)
                        // The plain mode draws through a mask, which comes out empty on a sidebar in a page's color.
                        .mathRenderingMode(.multicolor(base: color)).fixedSize().position(item.center)
                }
            }
            .allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    private static func placed(in layouts: Text.LayoutKey.Value, _ proxy: GeometryProxy) -> [Placed] {
        var result: [Placed] = []
        for text in layouts {
            let origin = proxy[text.origin]
            for line in text.layout {
                for run in line {
                    guard let formula = run[BrowserAskInlineFormula.self] else { continue }
                    let rect = run.typographicBounds.rect
                    result.append(
                        Placed(
                            id: result.count, formula: formula,
                            center: CGPoint(x: origin.x + rect.midX, y: origin.y + rect.midY)))
                }
            }
        }
        return result
    }
}

/// A formula in one of Ask's texts, kept as vector PDF shapes in a bounded, memory-pressure-evicted `NSCache`.
@MainActor
final class BrowserAskFormulaAttachment: NSTextAttachment {
    // MARK: - Static Variables

    private static let cache: NSCache<NSString, BrowserAskFormulaAttachment> = MathCacheRegistry.make(
        countLimit: 512, totalCostLimit: 8 * 1_024 * 1_024)

    // MARK: - Variables

    nonisolated(unsafe) private(set) var shapes: CGPDFPage?

    // MARK: - Actions

    static func named(
        _ raw: String, fontSize: CGFloat, color: Color, colorScheme: ColorScheme
    ) -> BrowserAskFormulaAttachment? {
        let key = "\(raw)|\(fontSize)|\(color)|\(colorScheme)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let formula = BrowserAskInlineFormula(raw, fontSize: fontSize) else { return nil }
        let view = Math(formula.latex)
            .mathTypesettingStyle(.text).mathFont(formula.font).mathRenderingMode(.multicolor(base: color))
            .fixedSize().frame(width: formula.size.width, height: formula.size.height)
            .environment(\.colorScheme, colorScheme)
        let data = NSMutableData()
        ImageRenderer(content: view).render { size, draw in
            var box = CGRect(origin: .zero, size: size)
            guard let consumer = CGDataConsumer(data: data),
                let context = CGContext(consumer: consumer, mediaBox: &box, nil)
            else { return }
            context.beginPDFPage(nil)
            draw(context)
            context.endPDFPage()
            context.closePDF()
        }
        guard let provider = CGDataProvider(data: data), let page = CGPDFDocument(provider)?.page(at: 1) else {
            return nil
        }
        let attachment = BrowserAskFormulaAttachment(data: nil, ofType: nil)
        attachment.shapes = page
        #if os(macOS)
            attachment.image = NSImage(size: formula.size)
        #else
            attachment.image = UIImage()
        #endif
        attachment.bounds = CGRect(origin: CGPoint(x: 0, y: -formula.descent), size: formula.size)
        cache.setObject(attachment, forKey: key, cost: max(1, data.length))
        return attachment
    }
}
