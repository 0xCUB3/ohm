import SwiftUI
@_spi(Textual) import SwiftUIMath

/// Shared bounded `NSCache` factory with automatic eviction under macOS/iOS memory pressure.
private final class MathCacheBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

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
        cache.countLimit = countLimit
        cache.totalCostLimit = totalCostLimit
        shared.lock.lock()
        shared.evictors.append { [weak cache] in cache?.removeAllObjects() }
        shared.lock.unlock()
        return cache
    }

    private func evictAll() {
        lock.lock()
        let current = evictors
        lock.unlock()
        for evict in current { evict() }
    }
}

/// Shared scanner for LaTeX environment tags (`\begin{...}` / `\end{...}`) and escape-aware brace matching.
private enum LaTeXScanner {
    static func readEnvironment(
        prefix: String, in text: String, at index: String.Index
    ) -> (name: String, nextIndex: String.Index)? {
        guard text[index...].hasPrefix(prefix) else { return nil }
        let nameStart = text.index(index, offsetBy: prefix.count)
        guard let close = text[nameStart...].firstIndex(of: "}") else { return nil }
        return (String(text[nameStart..<close]), text.index(after: close))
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
/// into Markdown spans and inline LaTeX spans (`$...$`, `\(...\)`), ignoring code fences
/// and inline code spans and avoiding false positives on currency (`$5`).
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
        var result: [Block] = []
        var paragraph: [String] = []
        var code: (marker: Character, length: Int, language: String?, lines: [String])?
        var mathBlock: (closing: String, lines: [String])?
        let lines = text.components(separatedBy: "\n")
        var lineIndex = 0
        var list: [ListItem] = []
        var listIndents: [Int] = []
        var isAfterBlank = false

        func endParagraphText() {
            if !paragraph.isEmpty { result.append(.paragraph(paragraph.joined(separator: "\n"))) }
            paragraph = []
        }
        func endList() {
            if !list.isEmpty { result.append(.list(list)) }
            list = []
            listIndents = []
        }
        func endParagraph() {
            endList()
            endParagraphText()
        }
        func addsToList(_ line: String) -> Bool {
            let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            guard let item = listItem(line.trimmingCharacters(in: .whitespaces)) else {
                guard !list.isEmpty, !isAfterBlank || indent >= 2 else { return false }
                list[list.count - 1].text += (isAfterBlank ? "\n\n" : "\n") + line.trimmingCharacters(in: .whitespaces)
                return true
            }
            if list.isEmpty, case .number(let number) = item.marker, number.dropLast() != "1", !paragraph.isEmpty {
                return false
            }
            endParagraphText()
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

            if let openCode = code {
                if let closeFence = codeFenceMarker(in: trimmed),
                    closeFence.character == openCode.marker,
                    closeFence.length >= openCode.length,
                    trimmed.dropFirst(closeFence.length).trimmingCharacters(in: .whitespaces).isEmpty
                {
                    result.append(.code(language: openCode.language, code: openCode.lines.joined(separator: "\n")))
                    code = nil
                } else {
                    code?.lines.append(line)
                }
                lineIndex += 1
                continue
            }
            if let openMath = mathBlock {
                if trimmed.hasSuffix(openMath.closing) {
                    let isEnv = openMath.closing.hasPrefix("\\end{")
                    let last = isEnv ? trimmed : String(trimmed.dropLast(openMath.closing.count))
                    let body = (openMath.lines + [last]).joined(separator: "\n")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !body.isEmpty { result.append(.displayMath(body)) }
                    mathBlock = nil
                } else {
                    mathBlock?.lines.append(line)
                }
                lineIndex += 1
                continue
            }
            if let parsedTable = parseTable(in: lines, startingAt: lineIndex) {
                endParagraph()
                result.append(parsedTable.block)
                lineIndex = parsedTable.nextIndex
                continue
            }
            if let openFence = codeFenceMarker(in: trimmed) {
                let info = trimmed.dropFirst(openFence.length).trimmingCharacters(in: .whitespaces)
                if openFence.character != "`" || !info.contains("`") {
                    endParagraph()
                    code = (openFence.character, openFence.length, info.isEmpty ? nil : info, [])
                    lineIndex += 1
                    continue
                }
            }
            if let pictures = pictures(in: trimmed) {
                endParagraph()
                if case .pictures(let before)? = result.last {
                    result[result.count - 1] = .pictures(before + pictures)
                } else {
                    result.append(.pictures(pictures))
                }
            } else if trimmed.hasPrefix("<details"),
                let end = lines[lineIndex...].firstIndex(where: { $0.contains("</details>") })
            {
                endParagraph()
                result.append(details(lines[lineIndex...end].joined(separator: "\n")))
                lineIndex = end + 1
                isAfterBlank = false
                continue
            } else if isHorizontalRule(trimmed) {
                endParagraph()
                result.append(.divider)
            } else if let closing = trimmed.hasPrefix("$$") ? "$$" : trimmed.hasPrefix("\\[") ? "\\]" : nil {
                endParagraph()
                let afterOpen = String(trimmed.dropFirst(2))
                let first = afterOpen.trimmingCharacters(in: .whitespaces)
                if let closeRange = afterOpen.range(of: closing), closeRange.upperBound == afterOpen.endIndex {
                    let inner = String(afterOpen[..<closeRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                    if !inner.isEmpty { result.append(.displayMath(inner)) }
                } else if afterOpen.contains(closing), let inlineSplit = splitInlineDisplayMath(line) {
                    result.append(contentsOf: inlineSplit)
                } else {
                    mathBlock = (closing, first.isEmpty ? [] : [first])
                }
            } else if let env = LaTeXScanner.readEnvironment(prefix: "\\begin{", in: trimmed, at: trimmed.startIndex),
                bareDisplayEnvs.contains(env.name)
            {
                endParagraph()
                let closing = "\\end{\(env.name)}"
                if trimmed.contains(closing) {
                    result.append(.displayMath(trimmed))
                } else {
                    mathBlock = (closing, [trimmed])
                }
            } else if let inlineSplit = splitInlineDisplayMath(line) {
                endParagraph()
                result.append(contentsOf: inlineSplit)
            } else if trimmed.isEmpty {
                endParagraphText()
                isAfterBlank = true
                lineIndex += 1
                continue
            } else if let heading = parseHeading(trimmed) {
                endParagraph()
                result.append(.heading(level: heading.level, text: heading.text))
            } else if isQuoteLine(trimmed) {
                endList()
                if let last = paragraph.last, !isQuoteLine(last) { endParagraph() }
                paragraph.append(trimmed)
            } else if !addsToList(line) {
                endList()
                if let last = paragraph.last, isQuoteLine(last) { endParagraph() }
                paragraph.append(line)
            }
            isAfterBlank = false
            lineIndex += 1
        }

        if let openCode = code {
            result.append(.code(language: openCode.language, code: openCode.lines.joined(separator: "\n")))
        }
        if let openMath = mathBlock, !openMath.lines.isEmpty {
            // Unclosed display math while streaming: render cleanly as raw text until closed.
            endList()
            paragraph.append(openMath.lines.joined(separator: "\n"))
        }
        endParagraph()
        return result
    }

    static func inlineSegments(in text: String) -> [InlineSegment] {
        var segments: [InlineSegment] = []
        var buffer = ""
        let chars = Array(text)
        var i = 0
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
            if ch == "\\", i + 1 < chars.count, chars[i + 1] == "(",
                let closeIdx = findClosingParenMath(in: chars, from: i + 2)
            {
                let inner = String(chars[(i + 2)..<closeIdx]).trimmingCharacters(in: .whitespaces)
                if !inner.isEmpty {
                    flush()
                    segments.append(.math(inner, raw: String(chars[i..<(closeIdx + 2)])))
                    i = closeIdx + 2
                    continue
                }
            }
            if ch == "\\", i + 1 < chars.count, chars[i + 1] == "$" {
                buffer.append("$")
                i += 2
                continue
            }
            if ch == "$", i + 1 < chars.count, chars[i + 1] != "$",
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

    private static func appendCodeSpan(
        in chars: [Character], from start: Int, to out: inout String, requireClosed: Bool = false
    ) -> Int {
        let span = codeSpan(in: chars, from: start)
        let end = (!requireClosed || span.isClosed) ? span.end : start + chars[start...].prefix { $0 == "`" }.count
        out.append(contentsOf: chars[start..<end])
        return end
    }

    /// Where the code span that opens at `start` ends, and whether it closes.
    private static func codeSpan(in chars: [Character], from start: Int) -> (end: Int, isClosed: Bool) {
        let ticks = chars[start...].prefix { $0 == "`" }.count
        var i = start + ticks
        while i < chars.count {
            let run = chars[i...].prefix { $0 == "`" }.count
            i += max(1, run)
            if run == ticks { return (i, true) }
        }
        return (i, false)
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
        if ["-", "*", "+", "•"].contains(marker) {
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
        let stripped = trimmed.filter { !$0.isWhitespace }
        guard stripped.count >= 3, let first = stripped.first, first == "-" || first == "*" || first == "_" else {
            return false
        }
        return stripped.allSatisfy { $0 == first }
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
    private static func splitInlineDisplayMath(_ line: String) -> [Block]? {
        guard line.contains("$$") || line.contains("\\[") else { return nil }
        var blocks: [Block] = []
        var buffer = ""
        let chars = Array(line)
        var i = 0
        var foundDisplay = false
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
            if i + 1 < chars.count,
                (chars[i] == "$" && chars[i + 1] == "$") || (chars[i] == "\\" && chars[i + 1] == "[")
            {
                let close: [Character] = chars[i] == "$" ? ["$", "$"] : ["\\", "]"]
                if let closeIdx = (i + 2..<max(i + 2, chars.count - 1)).first(where: {
                    chars[$0...($0 + 1)].elementsEqual(close)
                }) {
                    let inner = String(chars[(i + 2)..<closeIdx]).trimmingCharacters(in: .whitespaces)
                    if !inner.isEmpty {
                        flush()
                        blocks.append(.displayMath(inner))
                        foundDisplay = true
                        i = closeIdx + 2
                        continue
                    }
                }
            }
            buffer.append(chars[i])
            i += 1
        }
        guard foundDisplay else { return nil }
        flush()
        return blocks
    }

    private static func parseTable(in lines: [String], startingAt startIndex: Int) -> (block: Block, nextIndex: Int)? {
        guard startIndex + 2 < lines.count,
            let headers = splitTableCells(lines[startIndex]), !headers.isEmpty,
            let alignments = parseTableAlignments(lines[startIndex + 1]), alignments.count == headers.count
        else { return nil }
        var rows: [[String]] = []
        var idx = startIndex + 2
        while idx < lines.count {
            let trimmed = lines[idx].trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, trimmed.contains("|"), let cells = splitTableCells(lines[idx]) else { break }
            rows.append(
                Array(cells.prefix(headers.count)) + repeatElement("", count: max(0, headers.count - cells.count)))
            idx += 1
        }
        return rows.isEmpty ? nil : (.table(headers: headers, alignments: alignments, rows: rows), idx)
    }

    private static func splitTableCells(_ line: String) -> [String]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|") else { return nil }
        var cells: [String] = []
        var current = ""
        let chars = Array(trimmed)
        var i = 0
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

    private static func parseTableAlignments(_ line: String) -> [TableAlignment]? {
        guard let cells = splitTableCells(line), !cells.isEmpty else { return nil }
        var alignments: [TableAlignment] = []
        alignments.reserveCapacity(cells.count)
        for cell in cells {
            let trimmed = cell.trimmingCharacters(in: .whitespaces)
            let (lead, trail) = (trimmed.hasPrefix(":"), trimmed.hasSuffix(":"))
            let core = trimmed.dropFirst(lead ? 1 : 0).dropLast(trail && trimmed.count > (lead ? 1 : 0) ? 1 : 0)
            guard !core.isEmpty, core.allSatisfy({ $0 == "-" }) else { return nil }
            alignments.append(lead && trail ? .center : (trail ? .trailing : .leading))
        }
        return alignments
    }

    private static func findClosingParenMath(in chars: [Character], from start: Int) -> Int? {
        for j in start..<max(start, chars.count - 1) {
            if chars[j] == "\n" { return nil }
            if chars[j] == "\\", chars[j + 1] == ")" { return j }
        }
        return nil
    }

    private static func findClosingDollarMath(in chars: [Character], from start: Int) -> Int? {
        guard start < chars.count, !chars[start].isWhitespace else { return nil }
        var j = start
        while j < chars.count {
            if chars[j] == "\n" { return nil }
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
        return inner.contains { "\\^_=<>+-/*".contains($0) }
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
    private static let unwrappedEnvs = ["equation*", "equation", "multline*", "multline"]
    private static let envAliases: [(String, String)] = [
        ("align*", "aligned"), ("align", "aligned"), ("gather*", "gather"),
        ("gathered", "gather"), ("dcases", "cases"), ("rcases", "cases"),
    ]
    private static let macroAliases: [(String, String)] = [
        ("\\operatorname{", "\\mathrm{"), ("\\boldsymbol{", "\\bm{"),
        ("\\mathbbm{", "\\mathbb{"), ("\\iff", "\\Longleftrightarrow"),
    ]
    private static let commaSeparators = [
        ",\\qquad", ", \\qquad", ",\\quad", ", \\quad", ",\\;", ", \\;",
        ",\\:", ", \\:", ",\\ ", ", \\ ", ",~", ", ~",
    ]
    private static let bareQuadSeparators = ["\\qquad", "\\quad"]
    private static let matrixEnvs: Set<String> = [
        "matrix", "pmatrix", "bmatrix", "Bmatrix", "vmatrix", "Vmatrix", "smallmatrix", "array", "cases",
    ]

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
                                .defaultScrollAnchor(.leading)
                                .mask {
                                    HStack(spacing: 0) {
                                        Rectangle()
                                        LinearGradient(
                                            colors: [.black, .clear], startPoint: .leading, endPoint: .trailing
                                        )
                                        .frame(width: 24)
                                    }
                                }
                            } else {
                                equation(line.expr, font: font, isBoxed: prepared.isBoxed)
                                    .frame(maxWidth: .infinity).allowsHitTesting(false)
                            }
                            if let tag = prepared.tag, index == lines.count - 1 {
                                Text(verbatim: "(\(tag))")
                                    .font(.system(size: max(11, fontSize - 2)))
                                    .foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                    }
                }
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .accessibilityLabel(Text(verbatim: latex))
                .contextMenu {
                    Button("Copy LaTeX", systemImage: "doc.on.doc") { OrbitAskMarkdownView.copyString(latex) }
                }
            } else {
                Text(verbatim: latex).font(.caption.monospaced()).foregroundStyle(.primary).textSelection(.enabled)
            }
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: { newWidth in
            if newWidth > 40, abs(containerWidth - newWidth) > 2 { containerWidth = newWidth }
        }
    }

    private func equation(_ latex: String, font: Math.Font, isBoxed: Bool) -> some View {
        Math(Self.unbroken(#"\displaystyle "# + latex))
            .mathTypesettingStyle(.display)
            .mathFont(font)
            .mathRenderingMode(.multicolor)
            .padding(.vertical, isBoxed ? 8 : 2)
            .padding(.horizontal, isBoxed ? 10 : 0)
            .overlay {
                if isBoxed {
                    RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(
                        .secondary.opacity(0.6), lineWidth: 1)
                }
            }
    }

    /// `formula` in one piece so pixel-rounded widths never break it across lines.
    static func unbroken(_ formula: String) -> String {
        #"\begin{matrix}"# + formula + #"\end{matrix}"#
    }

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
        if text.hasPrefix("\\boxed{"),
            let boxedRange = LaTeXScanner.findCommand("\\boxed", in: text),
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
                let stacked = stackedPieces.count > 1 ? measured(stackedPieces, font: font) : nil
                let whole = RenderLine(expr: prepared, width: bounds.width)
                entry = MeasuredLines(whole: whole, stacked: stacked, fallback: [])
            } else {
                let unwrapped = unwrapAlignedEnvironment(prepared)
                entry = MeasuredLines(
                    whole: nil, stacked: nil, fallback: measured(splitTopLevelEquations(unwrapped), font: font) ?? [])
            }
            linesCache.setObject(MathCacheBox(entry), forKey: key, cost: max(1, raw.utf8.count * 2 + 64))
        }
        guard let whole = entry.whole else { return entry.fallback }
        if whole.width > maxWidth, let stacked = entry.stacked { return stacked }
        return [whole]
    }

    /// Translates KaTeX/AMS environments and macros into equivalents SwiftUIMath typesets natively.
    static func prepareForSwiftUIMath(_ raw: String) -> String {
        var out = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for env in unwrappedEnvs {
            let open = "\\begin{\(env)}"
            let close = "\\end{\(env)}"
            if out.hasPrefix(open), out.hasSuffix(close) {
                out = String(out.dropFirst(open.count).dropLast(close.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        for (from, to) in envAliases {
            out = out.replacingOccurrences(of: "\\begin{\(from)}", with: "\\begin{\(to)}")
                .replacingOccurrences(of: "\\end{\(from)}", with: "\\end{\(to)}")
        }
        out = convertArrayEnvironmentsToMatrix(out)
        for (from, to) in macroAliases { out = out.replacingOccurrences(of: from, with: to) }
        while let boxed = LaTeXScanner.findCommand("\\boxed", in: out) {
            out.replaceSubrange(boxed.fullRange, with: boxed.argument)
        }
        while let tag = LaTeXScanner.findCommand("\\tag", in: out) {
            out.removeSubrange(tag.fullRange)
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Splits a wide equation on top-level spacing/comma separators outside environments and delimiters.
    static func splitTopLevelQuadSeparators(_ text: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var envDepth = 0
        var braceDepth = 0
        var parenDepth = 0
        var i = text.startIndex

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
            if let env = LaTeXScanner.readEnvironment(prefix: "\\begin{", in: text, at: i) {
                envDepth += 1
                current.append(contentsOf: text[i..<env.nextIndex])
                i = env.nextIndex
                continue
            }
            if let env = LaTeXScanner.readEnvironment(prefix: "\\end{", in: text, at: i) {
                envDepth = max(0, envDepth - 1)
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
            guard bounds.width > 0.5, bounds.size.height > 0.5 else { return nil }
            return RenderLine(expr: cleaned, width: bounds.width)
        }
        return lines.count == pieces.count ? lines : nil
    }

    private static func unwrapAlignedEnvironment(_ text: String) -> String {
        guard text.hasPrefix("\\begin{aligned}"), text.hasSuffix("\\end{aligned}") else { return text }
        return String(text.dropFirst("\\begin{aligned}".count).dropLast("\\end{aligned}".count))
            .replacingOccurrences(of: "&=", with: "=")
            .replacingOccurrences(of: "&", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func convertArrayEnvironmentsToMatrix(_ text: String) -> String {
        guard text.contains("\\begin{array}") else { return text }
        var out = ""
        out.reserveCapacity(text.count)
        var i = text.startIndex
        while i < text.endIndex {
            if let env = LaTeXScanner.readEnvironment(prefix: "\\begin{", in: text, at: i), env.name == "array" {
                out.append("\\begin{matrix}")
                i = env.nextIndex
                while i < text.endIndex, text[i].isWhitespace { i = text.index(after: i) }
                if i < text.endIndex, text[i] == "{" { i = LaTeXScanner.endOfBraces(in: text, from: i) }
            } else if let env = LaTeXScanner.readEnvironment(prefix: "\\end{", in: text, at: i), env.name == "array" {
                out.append("\\end{matrix}")
                i = env.nextIndex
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
        var out = ""
        out.reserveCapacity(text.count + 16)
        var i = text.startIndex
        var matrixDepth = 0
        var atCellStart = false

        while i < text.endIndex {
            if let env = LaTeXScanner.readEnvironment(prefix: "\\begin{", in: text, at: i) {
                out.append(contentsOf: text[i..<env.nextIndex])
                i = env.nextIndex
                if matrixEnvs.contains(env.name) {
                    matrixDepth += 1
                    if env.name == "array", i < text.endIndex, text[i] == "{" {
                        let end = LaTeXScanner.endOfBraces(in: text, from: i)
                        out.append(contentsOf: text[i..<end])
                        i = end
                    }
                    atCellStart = true
                }
                continue
            }
            if let env = LaTeXScanner.readEnvironment(prefix: "\\end{", in: text, at: i) {
                out.append(contentsOf: text[i..<env.nextIndex])
                i = env.nextIndex
                if matrixEnvs.contains(env.name) {
                    matrixDepth = max(0, matrixDepth - 1)
                    atCellStart = false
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
                let isLeadingMinus = atCellStart && ch == "-"
                out.append(isLeadingMinus ? "{-}" : String(ch))
                atCellStart = ch == "&" || (atCellStart && ch.isWhitespace)
                i = text.index(after: i)
                continue
            }
            out.append(text[i])
            i = text.index(after: i)
        }
        return out
    }

    private static func splitTopLevelEquations(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        var envDepth = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            current = current.isEmpty ? trimmed : "\(current) \(trimmed)"
            envDepth = max(0, envDepth + LaTeXScanner.environmentDepthDelta(in: trimmed))
            if envDepth == 0 {
                let piece = current.hasSuffix("\\\\") ? String(current.dropLast(2)) : current
                if !piece.trimmingCharacters(in: .whitespaces).isEmpty {
                    result.append(piece.trimmingCharacters(in: .whitespaces))
                }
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

    // MARK: - Actions

    static func inlineMarkdown(_ text: String) -> AttributedString {
        guard
            let parsed = try? AttributedString(
                markdown: raisingNotes(in: text),
                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        else { return AttributedString(text) }
        var styled = parsed
        for run in styled.runs where run.inlinePresentationIntent?.contains(.code) == true {
            styled[run.range].backgroundColor = .primary.opacity(0.08)
        }
        return styled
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
        let runs: [InlineRun]
        if !segments.contains(where: { if case .math = $0 { true } else { false } }) {
            runs = [.attributed(inlineMarkdown(text))]
        } else {
            runs = mergeInlineMath(segments, source: text)
        }
        runsCache.setObject(MathCacheBox(runs), forKey: key, cost: max(1, text.utf8.count * 2 + 64))
        return runs
    }

    var body: some View {
        let runs = Self.inlineRuns(in: text)
        if runs.count == 1, case .attributed(let attributed) = runs[0] {
            Text(sized(attributed)).font(font).foregroundStyle(isMuted ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
        } else if runs.count == 1, case .math(let latex, let raw, let url?) = runs[0] {
            Link(destination: url) {
                mathText(latex: latex, raw: raw).modifier(BrowserAskInlineMathOverlay(color: .accentColor))
            }
            .font(font).fixedSize(horizontal: false, vertical: true)
        } else {
            runs.reduce(Text("")) { partial, run in
                switch run {
                case .attributed(let attributed): return partial + Text(sized(attributed))
                case .math(let latex, let raw, let url):
                    let piece =
                        url.map { Text(Self.linkedMathFallback(latex: latex, raw: raw, link: $0)) }
                        ?? mathText(latex: latex, raw: raw)
                    return partial + piece
                }
            }
            .modifier(BrowserAskInlineMathOverlay(color: isMuted ? .secondary : .primary))
            .font(font).foregroundStyle(isMuted ? .secondary : .primary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func sized(_ text: AttributedString) -> AttributedString {
        var text = text
        for run in text.runs where run.inlinePresentationIntent?.contains(.code) == true {
            text[run.range].font = .system(size: mathFontSize * 0.88, design: .monospaced)
        }
        return text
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
        let existing = Set(source.unicodeScalars)
        var nextScalar: UInt32 = 0xE000
        var placeholders: [Unicode.Scalar: (latex: String, raw: String)] = [:]
        var combined = ""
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
            var chunkStart = run.range.lowerBound
            var cursor = chunkStart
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

    var room: Text {
        Text(Image(size: size) { _ in }).baselineOffset(-descent).customAttribute(self)
    }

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
        latex = wrapped
        font = mathFont
        size = CGSize(width: bounds.width + 2, height: bounds.size.height)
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
                        .mathTypesettingStyle(.text)
                        .mathFont(item.formula.font)
                        // The plain mode draws through a mask, which comes out empty on a sidebar in a page's color.
                        .mathRenderingMode(.multicolor(base: color))
                        .fixedSize()
                        .position(item.center)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private static func placed(in layouts: Text.LayoutKey.Value, _ proxy: GeometryProxy) -> [Placed] {
        var result: [Placed] = []
        for text in layouts {
            let origin = proxy[text.origin]
            for run in text.layout.flatMap(Array.init) {
                guard let formula = run[BrowserAskInlineFormula.self] else { continue }
                let rect = run.typographicBounds.rect
                result.append(
                    Placed(
                        id: result.count, formula: formula,
                        center: CGPoint(x: origin.x + rect.midX, y: origin.y + rect.midY)))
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
            .mathTypesettingStyle(.text)
            .mathFont(formula.font)
            .mathRenderingMode(.multicolor(base: color))
            .fixedSize()
            .frame(width: formula.size.width, height: formula.size.height)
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
