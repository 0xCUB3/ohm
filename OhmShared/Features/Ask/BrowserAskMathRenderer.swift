import SwiftUI
@_spi(Textual) import SwiftUIMath

/// Parses Markdown text into blocks including display math (`$$...$$`, `\[...\]`),
/// pipe tables, headings, code fences, and paragraphs, and splits inline paragraphs
/// into Markdown spans and inline LaTeX spans (`$...$`, `\(...\)`), ignoring code fences
/// and inline code spans and avoiding false positives on currency (`$5`).
enum BrowserAskMathParser {
    enum TableAlignment: Hashable {
        case leading
        case center
        case trailing

        var horizontalAlignment: HorizontalAlignment {
            switch self {
            case .leading: .leading
            case .center: .center
            case .trailing: .trailing
            }
        }

        var nsAlignment: NSTextAlignment {
            switch self {
            case .leading: .natural
            case .center: .center
            case .trailing: .right
            }
        }

        var textAlignment: TextAlignment {
            switch self {
            case .leading: .leading
            case .center: .center
            case .trailing: .trailing
            }
        }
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

    private static let bareDisplayEnvs: Set<String> = [
        "equation", "equation*", "align", "align*", "aligned",
        "gather", "gather*", "gathered", "multline", "multline*",
    ]
    private static let taskBoxes: [(String, Bool)] = [("[ ] ", false), ("[x] ", true), ("[X] ", true)]

    static func blocks(in text: String) -> [Block] {
        var result: [Block] = []
        var paragraph: [String] = []
        var code: (marker: Character, length: Int, language: String?, lines: [String])?
        var mathBlock: (closing: String, lines: [String])?
        let lines = text.components(separatedBy: "\n")
        var lineIndex = 0
        var list: [ListItem] = []
        /// Where the text of each open list's items starts.
        var listIndents: [Int] = []
        var isAfterBlank = false

        func endList() {
            if !list.isEmpty { result.append(.list(list)) }
            list = []
            listIndents = []
        }

        /// Takes `line` when it starts a list item or goes on with one.
        func addsToList(_ line: String) -> Bool {
            let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            guard let item = listItem(line.trimmingCharacters(in: .whitespaces)) else {
                // A line right below an item belongs to it, as does an indented one after a blank line.
                guard !list.isEmpty, !isAfterBlank || indent >= 2 else { return false }
                list[list.count - 1].text += (isAfterBlank ? "\n\n" : "\n") + line.trimmingCharacters(in: .whitespaces)
                return true
            }
            if list.isEmpty, case .number(let number) = item.marker, number.dropLast() != "1", !paragraph.isEmpty {
                return false
            }
            endParagraphText()
            while let last = listIndents.last, indent < last { listIndents.removeLast() }
            // Two spaces nest too, which many models write below a numbered item.
            list.append(
                ListItem(
                    marker: item.marker, depth: listIndents.count, text: item.text,
                    isLoose: isAfterBlank && !list.isEmpty))
            listIndents.append(indent + 2)
            return true
        }

        func endParagraph() {
            endList()
            endParagraphText()
        }

        func endParagraphText() {
            if !paragraph.isEmpty {
                result.append(.paragraph(paragraph.joined(separator: "\n")))
                paragraph = []
            }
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
                    var mathLines = openMath.lines
                    let isEnvironment = openMath.closing.hasPrefix("\\end{")
                    mathLines.append(isEnvironment ? trimmed : String(trimmed.dropLast(openMath.closing.count)))
                    let body = mathLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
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
                let end = lines[lineIndex...].firstIndex(where: closesDetails)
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
            } else if let envName = leadingBareDisplayEnvironment(trimmed, allowed: Self.bareDisplayEnvs) {
                endParagraph()
                let closing = "\\end{\(envName)}"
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
        if let openMath = mathBlock {
            // Unclosed display math while streaming: render cleanly as raw text until closed.
            let body = openMath.lines.joined(separator: "\n")
            if !body.isEmpty {
                endList()
                paragraph.append(body)
            }
        }
        endParagraph()
        return result
    }

    /// Where the code span that opens at `start` ends, past its closing backticks or at the end of the text, and
    /// whether it closes.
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

    private static func closesDetails(_ line: String) -> Bool { line.contains("</details>") }

    private static func details(_ html: String) -> Block {
        let summary = html.firstMatch(of: /<summary[^>]*>([\s\S]*?)<\/summary>/)
        let body = (summary.map { String(html[$0.range.upperBound...]) } ?? html)
            .replacing(/<\/?details[^>]*>/, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        let title = summary?.1.replacing(/<[^>]+>/, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        return .details(summary: title ?? String(localized: "Details"), body: body)
    }

    private static func codeFenceMarker(in trimmed: String) -> (character: Character, length: Int)? {
        guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
        let length = trimmed.prefix(while: { $0 == first }).count
        guard length >= 3 else { return nil }
        return (first, length)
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
        guard trimmed.count >= 3 else { return false }
        let stripped = trimmed.filter { !$0.isWhitespace }
        guard stripped.count >= 3, let first = stripped.first, first == "-" || first == "*" || first == "_" else {
            return false
        }
        return stripped.allSatisfy { $0 == first }
    }

    private static func parseHeading(_ trimmed: String) -> (level: Int, text: String)? {
        let hashes = trimmed.prefix(while: { $0 == "#" })
        guard !hashes.isEmpty, hashes.count <= 6 else { return nil }
        let rest = trimmed.dropFirst(hashes.count)
        guard rest.first == " " || rest.first == "\t" else { return nil }
        let title = rest.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return nil }
        return (hashes.count, title)
    }

    private static func leadingBareDisplayEnvironment(_ trimmed: String, allowed: Set<String>) -> String? {
        guard trimmed.hasPrefix("\\begin{") else { return nil }
        let start = trimmed.index(trimmed.startIndex, offsetBy: 7)
        guard let close = trimmed[start...].firstIndex(of: "}") else { return nil }
        let name = String(trimmed[start..<close])
        return allowed.contains(name) ? name : nil
    }

    /// Splits a paragraph line containing inline display math (`$$...$$` or `\[...\]`)
    /// outside backtick code spans into alternating paragraph and displayMath blocks.
    private static func splitInlineDisplayMath(_ line: String) -> [Block]? {
        guard line.contains("$$") || line.contains("\\[") else { return nil }
        var blocks: [Block] = []
        var buffer = ""
        let chars = Array(line)
        var i = 0
        var foundDisplay = false

        func flushText() {
            let trimmed = buffer.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { blocks.append(.paragraph(trimmed)) }
            buffer = ""
        }

        while i < chars.count {
            if chars[i] == "`" {
                let end = codeSpan(in: chars, from: i).end
                buffer.append(contentsOf: chars[i..<end])
                i = end
                continue
            }

            if i + 1 < chars.count,
                (chars[i] == "$" && chars[i + 1] == "$") || (chars[i] == "\\" && chars[i + 1] == "[")
            {
                let close: [Character] = chars[i] == "$" ? ["$", "$"] : ["\\", "]"]
                let closeIdx = (i + 2..<max(i + 2, chars.count - 1)).first { chars[$0...($0 + 1)].elementsEqual(close) }
                if let closeIdx {
                    let inner = String(chars[(i + 2)..<closeIdx]).trimmingCharacters(in: .whitespaces)
                    if !inner.isEmpty {
                        flushText()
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
        flushText()
        return blocks
    }

    private static func parseTable(in lines: [String], startingAt startIndex: Int) -> (block: Block, nextIndex: Int)? {
        guard startIndex + 2 < lines.count else { return nil }
        guard let headers = splitTableCells(lines[startIndex]), !headers.isEmpty else { return nil }
        guard let alignments = parseTableAlignments(lines[startIndex + 1]), alignments.count == headers.count else {
            return nil
        }

        var rows: [[String]] = []
        var idx = startIndex + 2
        while idx < lines.count {
            let trimmed = lines[idx].trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, trimmed.contains("|"), let cells = splitTableCells(lines[idx]) else {
                break
            }
            var normalized = Array(cells.prefix(headers.count))
            if normalized.count < headers.count {
                normalized.append(contentsOf: repeatElement("", count: headers.count - normalized.count))
            }
            rows.append(normalized)
            idx += 1
        }

        guard !rows.isEmpty else { return nil }
        return (.table(headers: headers, alignments: alignments, rows: rows), idx)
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
                let span = codeSpan(in: chars, from: i)
                let end = span.isClosed ? span.end : i + chars[i...].prefix { $0 == "`" }.count
                current.append(contentsOf: chars[i..<end])
                i = end
                continue
            }

            if chars[i] == "$", i + 1 < chars.count, chars[i + 1] != "$",
                let close = findClosingDollarMath(in: chars, from: i + 1)
            {
                current.append(contentsOf: chars[i...close])
                i = close + 1
                continue
            }

            if chars[i] == "\\", i + 1 < chars.count, chars[i + 1] == "|" {
                current.append("|")
                i += 2
                continue
            }
            if chars[i] == "|" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(chars[i])
            }
            i += 1
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))

        if trimmed.hasPrefix("|"), !cells.isEmpty {
            cells.removeFirst()
        }
        if trimmed.hasSuffix("|"), !trimmed.hasSuffix("\\|"), !cells.isEmpty {
            cells.removeLast()
        }
        return cells.isEmpty ? nil : cells
    }

    private static func parseTableAlignments(_ line: String) -> [TableAlignment]? {
        guard let cells = splitTableCells(line), !cells.isEmpty else { return nil }
        var alignments: [TableAlignment] = []
        alignments.reserveCapacity(cells.count)
        for cell in cells {
            let trimmed = cell.trimmingCharacters(in: .whitespaces)
            let hasLeadingColon = trimmed.hasPrefix(":")
            let hasTrailingColon = trimmed.hasSuffix(":")
            var core = Substring(trimmed)
            if hasLeadingColon { core = core.dropFirst() }
            if hasTrailingColon, !core.isEmpty { core = core.dropLast() }
            guard !core.isEmpty, core.allSatisfy({ $0 == "-" }) else { return nil }
            if hasLeadingColon && hasTrailingColon {
                alignments.append(.center)
            } else if hasTrailingColon {
                alignments.append(.trailing)
            } else {
                alignments.append(.leading)
            }
        }
        return alignments
    }

    static func inlineSegments(in text: String) -> [InlineSegment] {
        var segments: [InlineSegment] = []
        var buffer = ""
        let chars = Array(text)
        var i = 0

        func flushBuffer() {
            if !buffer.isEmpty {
                segments.append(.markdown(buffer))
                buffer = ""
            }
        }

        while i < chars.count {
            let ch = chars[i]

            // Preserve inline code spans verbatim so `$VAR` stays code.
            if ch == "`" {
                let end = codeSpan(in: chars, from: i).end
                buffer.append(contentsOf: chars[i..<end])
                i = end
                continue
            }

            // Explicit `\(...\)` inline math.
            if ch == "\\", i + 1 < chars.count, chars[i + 1] == "(" {
                if let closeIdx = findClosingParenMath(in: chars, from: i + 2) {
                    let inner = String(chars[(i + 2)..<closeIdx]).trimmingCharacters(in: .whitespaces)
                    let raw = String(chars[i..<(closeIdx + 2)])
                    if !inner.isEmpty {
                        flushBuffer()
                        segments.append(.math(inner, raw: raw))
                        i = closeIdx + 2
                        continue
                    }
                }
            }

            // Escaped `\$` is literal currency.
            if ch == "\\", i + 1 < chars.count, chars[i + 1] == "$" {
                buffer.append("$")
                i += 2
                continue
            }

            // Single `$...$` inline math (avoiding `$$` and currency like `$5 and $10`).
            if ch == "$", i + 1 < chars.count && chars[i + 1] != "$" {
                if let closeIdx = findClosingDollarMath(in: chars, from: i + 1) {
                    let inner = String(chars[(i + 1)..<closeIdx])
                    let raw = String(chars[i...closeIdx])
                    if !inner.isEmpty, isLikelyInlineMath(inner) {
                        flushBuffer()
                        segments.append(.math(inner, raw: raw))
                        i = closeIdx + 1
                        continue
                    }
                }
            }

            buffer.append(ch)
            i += 1
        }

        flushBuffer()
        return segments
    }

    private static func findClosingParenMath(in chars: [Character], from start: Int) -> Int? {
        var j = start
        while j + 1 < chars.count {
            if chars[j] == "\\", chars[j + 1] == ")" { return j }
            if chars[j] == "\n" { return nil }
            j += 1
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
                if j > start, !chars[j - 1].isWhitespace, j + 1 >= chars.count || !chars[j + 1].isNumber {
                    return j
                }
                return nil
            }
            j += 1
        }
        return nil
    }

    /// Distinguishes `$0 < c < 1$` or `$M$` from currency pairs like `$5 and $10`.
    private static func isLikelyInlineMath(_ inner: String) -> Bool {
        // Pure digits/punctuation followed by words starting with space (`5 and `) is currency.
        if let first = inner.first, first.isNumber {
            let words = inner.split(separator: " ")
            if words.count >= 2 {
                let hasMathSignal =
                    inner.contains("\\") || inner.contains("^") || inner.contains("_")
                    || inner.contains("=") || inner.contains("<") || inner.contains(">") || inner.contains("+")
                    || inner.contains("-") || inner.contains("/") || inner.contains("*")
                if !hasMathSignal { return false }
            }
        }
        return true
    }
}

/// Native CoreGraphics/Latin Modern Math display equation block that automatically
/// stacks wide comma/quad-separated equations and adds a trailing fade scroll cue
/// if a single wide matrix still exceeds container width.
struct BrowserAskDisplayMathBlock: View {
    let latex: String
    var fontSize: CGFloat = 15

    @State private var containerWidth: CGFloat = 480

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
                            // One that fits has nothing to scroll, and a scroller could open past it.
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
                                equation(line.expr, font: font, isBoxed: prepared.isBoxed).frame(maxWidth: .infinity)
                                    .allowsHitTesting(false)
                            }

                            if let tag = prepared.tag, index == lines.count - 1 {
                                Text(verbatim: "(\(tag))")
                                    .font(.system(size: max(11, fontSize - 2)))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                    }
                }
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .accessibilityLabel(Text(verbatim: latex))
                .contextMenu {
                    Button("Copy LaTeX", systemImage: "doc.on.doc") {
                        OrbitAskMarkdownView.copyString(latex)
                    }
                }
            } else {
                Text(verbatim: latex)
                    .font(.caption.monospaced())
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            if newWidth > 40, abs(containerWidth - newWidth) > 2 {
                containerWidth = newWidth
            }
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
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(.secondary.opacity(0.6), lineWidth: 1)
                }
            }
    }

    /// `formula` in one piece. The library measures again at a width rounded to the screen's pixels, and where that is a
    /// hair too narrow it breaks the formula and draws only part of it. The one cell of a matrix never breaks.
    static func unbroken(_ formula: String) -> String {
        #"\begin{matrix}"# + formula + #"\end{matrix}"#
    }

    struct RenderLine {
        let expr: String
        let width: CGFloat
    }

    struct DisplayDecorations {
        let body: String
        let isBoxed: Bool
        let tag: String?
    }

    /// Extracts an outer `\boxed{...}` frame and optional `\tag{...}` label so
    /// native SwiftUIMath renders them cleanly with standard LaTeX display math styling.
    static func extractDisplayDecorations(_ raw: String) -> DisplayDecorations {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var tag: String?
        if let tagRange = findCommandWithBracedArg("\\tag", in: text) {
            tag = tagRange.argument.trimmingCharacters(in: .whitespacesAndNewlines)
            text.removeSubrange(tagRange.fullRange)
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var isBoxed = false
        if text.hasPrefix("\\boxed{"),
            let boxedRange = findCommandWithBracedArg("\\boxed", in: text),
            boxedRange.fullRange == text.startIndex..<text.endIndex
        {
            isBoxed = true
            text = boxedRange.argument.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return DisplayDecorations(body: text, isBoxed: isBoxed, tag: tag)
    }

    /// Tries rendering `latex` whole first; if it overflows `maxWidth`, splits at top-level
    /// equation separators (`,\quad`, `,\;`, `, `, etc.) outside `\begin{...}...\end{...}`
    /// and `{...}` / `(...)` groups so multi-equation display lines stack cleanly.
    static func renderableLines(from raw: String, font: Math.Font, maxWidth: CGFloat) -> [RenderLine] {
        let prepared = prepareForSwiftUIMath(normalize(raw))
        let whole = Math.typographicBounds(for: prepared, fitting: .unspecified, font: font, style: .display)
        if whole.width > 0.5, whole.size.height > 0.5 {
            if whole.width > maxWidth {
                let stacked = splitTopLevelQuadSeparators(prepared)
                if stacked.count > 1, let lines = measured(stacked, font: font) { return lines }
            }
            return [RenderLine(expr: prepared, width: whole.width)]
        }
        // Fallback: unwrap multi-column aligned environments (>2 columns) or split top-level lines.
        let unwrapped = unwrapAlignedEnvironment(prepared)
        let pieces = splitTopLevelEquations(unwrapped)
        return measured(pieces, font: font) ?? []
    }

    /// Each piece as a line of its own, or nil when one of them can't be set.
    private static func measured(_ pieces: [String], font: Math.Font) -> [RenderLine]? {
        let lines = pieces.compactMap { piece -> RenderLine? in
            let cleaned = prepareForSwiftUIMath(normalize(piece))
            let bounds = Math.typographicBounds(for: cleaned, fitting: .unspecified, font: font, style: .display)
            guard bounds.width > 0.5, bounds.size.height > 0.5 else { return nil }
            return RenderLine(expr: cleaned, width: bounds.width)
        }
        return lines.count == pieces.count ? lines : nil
    }

    private static let unwrappedEnvs = ["equation*", "equation", "multline*", "multline"]
    private static let envAliases: [(String, String)] = [
        ("align*", "aligned"),
        ("align", "aligned"),
        ("gather*", "gather"),
        ("gathered", "gather"),
        ("dcases", "cases"),
        ("rcases", "cases"),
    ]
    private static let commaSeparators = [
        ",\\qquad", ", \\qquad",
        ",\\quad", ", \\quad",
        ",\\;", ", \\;",
        ",\\:", ", \\:",
        ",\\ ", ", \\ ",
        ",~", ", ~",
    ]
    private static let bareQuadSeparators = ["\\qquad", "\\quad"]
    private static let matrixEnvs: Set<String> = [
        "matrix", "pmatrix", "bmatrix", "Bmatrix", "vmatrix", "Vmatrix", "smallmatrix", "array", "cases",
    ]

    /// Translates KaTeX/AMS environments and macros (`align`, `align*`, `equation`,
    /// `gather*`, `gathered`, `dcases`, `array`, `\operatorname`, `\boldsymbol`, nested `\boxed`)
    /// into exact equivalents that SwiftUIMath typesets natively.
    static func prepareForSwiftUIMath(_ raw: String) -> String {
        var out = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        // Unwrap equation / equation* / multline / multline* environments.
        for env in unwrappedEnvs {
            let open = "\\begin{\(env)}"
            let close = "\\end{\(env)}"
            if out.hasPrefix(open), out.hasSuffix(close) {
                out = String(out.dropFirst(open.count).dropLast(close.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        // Map AMS environment aliases to SwiftUIMath's native table environments.
        for (from, to) in envAliases {
            out = out.replacingOccurrences(of: "\\begin{\(from)}", with: "\\begin{\(to)}")
            out = out.replacingOccurrences(of: "\\end{\(from)}", with: "\\end{\(to)}")
        }

        // Convert `\begin{array}{colspec}...\end{array}` to `\begin{matrix}...\end{matrix}`.
        out = convertArrayEnvironmentsToMatrix(out)

        // Map common KaTeX macros to native SwiftUIMath commands.
        out = out.replacingOccurrences(of: "\\operatorname{", with: "\\mathrm{")
        out = out.replacingOccurrences(of: "\\boldsymbol{", with: "\\bm{")
        out = out.replacingOccurrences(of: "\\mathbbm{", with: "\\mathbb{")
        out = out.replacingOccurrences(of: "\\iff", with: "\\Longleftrightarrow")

        // Unwrap any nested `\boxed{...}` or `\tag{...}` so SwiftUIMath never fails on them.
        while let boxed = findCommandWithBracedArg("\\boxed", in: out) {
            out.replaceSubrange(boxed.fullRange, with: boxed.argument)
        }
        while let tag = findCommandWithBracedArg("\\tag", in: out) {
            out.removeSubrange(tag.fullRange)
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func unwrapAlignedEnvironment(_ text: String) -> String {
        var out = text
        if out.hasPrefix("\\begin{aligned}"), out.hasSuffix("\\end{aligned}") {
            out = String(out.dropFirst("\\begin{aligned}".count).dropLast("\\end{aligned}".count))
                .replacingOccurrences(of: "&=", with: "=")
                .replacingOccurrences(of: "&", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return out
    }

    private static func convertArrayEnvironmentsToMatrix(_ text: String) -> String {
        guard text.contains("\\begin{array}") else { return text }
        var out = ""
        out.reserveCapacity(text.count)
        var i = text.startIndex
        while i < text.endIndex {
            if text[i...].hasPrefix("\\begin{array}") {
                out.append("\\begin{matrix}")
                i = text.index(i, offsetBy: "\\begin{array}".count)
                while i < text.endIndex, text[i].isWhitespace {
                    i = text.index(after: i)
                }
                if i < text.endIndex, text[i] == "{" { i = endOfBraces(in: text, from: i) }
                continue
            }
            if text[i...].hasPrefix("\\end{array}") {
                out.append("\\end{matrix}")
                i = text.index(i, offsetBy: "\\end{array}".count)
                continue
            }
            out.append(text[i])
            i = text.index(after: i)
        }
        return out
    }

    /// Past the brace that closes the one at `start`, or the end of the text.
    private static func endOfBraces(in text: String, from start: String.Index) -> String.Index {
        var depth = 0
        for i in text[start...].indices {
            if text[i] == "{" { depth += 1 }
            if text[i] == "}" { depth -= 1 }
            if depth == 0 { return text.index(after: i) }
        }
        return text.endIndex
    }

    private static func findCommandWithBracedArg(
        _ command: String,
        in text: String
    ) -> (fullRange: Range<String.Index>, argument: String)? {
        let prefix = command + "{"
        guard let start = text.range(of: prefix)?.lowerBound else { return nil }
        let argStart = text.index(start, offsetBy: prefix.count)
        var i = argStart
        var depth = 1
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
                if depth == 0 {
                    let fullEnd = text.index(after: i)
                    return (start..<fullEnd, String(text[argStart..<i]))
                }
            }
            i = text.index(after: i)
        }
        return nil
    }

    /// Splits a wide single-line equation block on top-level spacing/comma separators
    /// (`,\qquad`, `,\quad`, `,\;`, `,\:`, `,\ `, `,~`, or bare `\qquad`/`\quad`/`, ` between equations)
    /// while preserving anything inside `\begin{...}...\end{...}`, `{...}`, or `(...)`/`[...]`.
    static func splitTopLevelQuadSeparators(_ text: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var envDepth = 0
        var braceDepth = 0
        var parenDepth = 0
        var i = text.startIndex

        func matches(_ token: String) -> Bool {
            text[i...].hasPrefix(token)
        }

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
            if matches("\\begin{") {
                envDepth += 1
                current.append("\\begin{")
                i = text.index(i, offsetBy: 7)
                continue
            }
            if matches("\\end{") {
                envDepth = max(0, envDepth - 1)
                current.append("\\end{")
                i = text.index(i, offsetBy: 5)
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
            if envDepth == 0 && braceDepth == 0 && parenDepth == 0 {
                if let sep = commaSeparators.first(where: { matches($0) }) {
                    let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { parts.append(trimmed) }
                    current = ""
                    i = text.index(i, offsetBy: sep.count)
                    continue
                }
                if let sep = bareQuadSeparators.first(where: { matches($0) }),
                    splitIfEquations(at: text.index(i, offsetBy: sep.count))
                {
                    continue
                }
                if ch == "," {
                    let nextIdx = text.index(after: i)
                    if nextIdx < text.endIndex, text[nextIdx].isWhitespace, splitIfEquations(at: nextIdx) {
                        continue
                    }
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
        if out.hasSuffix("\\\\") {
            out = String(out.dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        out = wrapMatrixCellLeadingUnaryMinus(out)
        return out
    }

    /// Wraps cell-leading `-` inside matrix/array environments as `{-}` so `SwiftUIMath`
    /// renders unary `-c` tightly rather than with binary operator spacing (`- c`).
    private static func wrapMatrixCellLeadingUnaryMinus(_ text: String) -> String {
        guard text.contains("\\begin{"), text.contains("-") else { return text }
        var out = ""
        out.reserveCapacity(text.count + 16)
        var i = text.startIndex
        var matrixDepth = 0
        var atCellStart = false

        func readEnvName(after prefix: String) -> (name: String, nextIndex: String.Index)? {
            guard text[i...].hasPrefix(prefix) else { return nil }
            let nameStart = text.index(i, offsetBy: prefix.count)
            guard let closeBrace = text[nameStart...].firstIndex(of: "}") else { return nil }
            let name = String(text[nameStart..<closeBrace])
            return (name, text.index(after: closeBrace))
        }

        while i < text.endIndex {
            if let (envName, nextIdx) = readEnvName(after: "\\begin{") {
                out.append(contentsOf: text[i..<nextIdx])
                i = nextIdx
                if matrixEnvs.contains(envName) {
                    matrixDepth += 1
                    // Skip required column spec for `array`, e.g. `\begin{array}{cc}`.
                    if envName == "array", i < text.endIndex, text[i] == "{" {
                        let end = endOfBraces(in: text, from: i)
                        out.append(contentsOf: text[i..<end])
                        i = end
                    }
                    atCellStart = true
                }
                continue
            }
            if let (envName, nextIdx) = readEnvName(after: "\\end{") {
                out.append(contentsOf: text[i..<nextIdx])
                i = nextIdx
                if matrixEnvs.contains(envName) {
                    matrixDepth = max(0, matrixDepth - 1)
                    atCellStart = false
                }
                continue
            }

            if matrixDepth > 0 {
                if text[i...].hasPrefix("\\\\") {
                    out.append("\\\\")
                    i = text.index(i, offsetBy: 2)
                    // Preserve optional row spacing like `\\[4pt]`.
                    if i < text.endIndex, text[i] == "[" {
                        while i < text.endIndex {
                            let c = text[i]
                            out.append(c)
                            i = text.index(after: i)
                            if c == "]" { break }
                        }
                    }
                    atCellStart = true
                    continue
                }
                let ch = text[i]
                if ch == "&" {
                    out.append(ch)
                    i = text.index(after: i)
                    atCellStart = true
                    continue
                }
                if atCellStart {
                    if ch.isWhitespace {
                        out.append(ch)
                        i = text.index(after: i)
                        continue
                    }
                    if ch == "-" {
                        out.append("{-}")
                        i = text.index(after: i)
                        atCellStart = false
                        continue
                    }
                    atCellStart = false
                }
            }

            out.append(text[i])
            i = text.index(after: i)
        }
        return out
    }

    private static func countOccurrences(of token: String, in text: String) -> Int {
        var count = 0
        var searchStart = text.startIndex
        while let range = text.range(of: token, range: searchStart..<text.endIndex) {
            count += 1
            searchStart = range.upperBound
        }
        return count
    }

    private static func splitTopLevelEquations(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        var envDepth = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            let begins = countOccurrences(of: "\\begin{", in: trimmed)
            let ends = countOccurrences(of: "\\end{", in: trimmed)
            if !current.isEmpty { current.append(" ") }
            current.append(trimmed)
            envDepth = max(0, envDepth + begins - ends)
            if envDepth == 0 {
                var piece = current.trimmingCharacters(in: .whitespaces)
                if piece.hasSuffix("\\\\") { piece = String(piece.dropLast(2)) }
                if !piece.isEmpty { result.append(piece) }
                current = ""
            }
        }
        if !current.trimmingCharacters(in: .whitespaces).isEmpty {
            result.append(current.trimmingCharacters(in: .whitespaces))
        }
        return result
    }
}

/// Renders a paragraph containing mixed Markdown and inline LaTeX (`$...$`, `\(...\)`)
/// as one wrapping SwiftUI `Text`, caching Retina inline math images with exact
/// typographic baseline offsets so equations sit natively on the text baseline.
struct BrowserAskRichParagraph: View {
    enum InlineRun: Equatable {
        case attributed(AttributedString)
        case math(latex: String, raw: String, link: URL?)
    }

    let text: String
    var font: Font = .system(size: 13.5)
    var mathFontSize: CGFloat = 14
    var isMuted: Bool = false

    static func inlineMarkdown(_ text: String) -> AttributedString {
        if let parsed = try? AttributedString(
            markdown: raisingNotes(in: text),
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return styled(parsed)
        }
        return AttributedString(text)
    }

    private static let superscriptDigits = Array("⁰¹²³⁴⁵⁶⁷⁸⁹")

    /// `text` with the numbers of its footnotes raised, both where one is called for and where it stands.
    private static func raisingNotes(in text: String) -> String {
        guard text.contains("[^") else { return text }
        func raised(_ number: Substring) -> String {
            String(number.map { superscriptDigits[$0.wholeNumberValue ?? 0] })
        }
        // Between two backticks it is code, such as a pattern that leaves something out.
        return text.components(separatedBy: "`").enumerated().map { index, part in
            guard index.isMultiple(of: 2) else { return part }
            return part.replacing(/(?m)^\[\^([0-9]{1,3})\]:[ \t]*/) { raised($0.1) + " " }
                .replacing(/\[\^([0-9]{1,3})\]/) { raised($0.1) }
        }.joined(separator: "`")
    }

    /// Inline code a little smaller than the text around it, which it otherwise outgrows.
    private func sized(_ text: AttributedString) -> AttributedString {
        var text = text
        for run in text.runs where run.inlinePresentationIntent?.contains(.code) == true {
            text[run.range].font = .system(size: mathFontSize * 0.88, design: .monospaced)
        }
        return text
    }

    /// Sets inline code on a ground of its own, so it stands out of the sentence.
    private static func styled(_ parsed: AttributedString) -> AttributedString {
        var parsed = parsed
        for run in parsed.runs where run.inlinePresentationIntent?.contains(.code) == true {
            parsed[run.range].backgroundColor = .primary.opacity(0.08)
        }
        return parsed
    }

    static func linkedMathFallback(latex: String, raw: String, link: URL) -> AttributedString {
        let display = latex.isEmpty ? raw : latex
        var attributed = AttributedString(display)
        attributed.link = link
        return attributed
    }

    /// Parses the entire paragraph once so bold, italic, strikethrough, code, and links
    /// stay intact across inline math spans.
    static func inlineRuns(in text: String) -> [InlineRun] {
        let segments = BrowserAskMathParser.inlineSegments(in: text)
        guard segments.contains(where: { if case .math = $0 { true } else { false } }) else {
            return [.attributed(inlineMarkdown(text))]
        }

        let existingScalars = Set(text.unicodeScalars)
        var nextScalarValue: UInt32 = 0xE000
        var placeholderMap: [Unicode.Scalar: (latex: String, raw: String)] = [:]
        var combined = ""
        combined.reserveCapacity(text.count)

        for segment in segments {
            switch segment {
            case .markdown(let md):
                combined.append(md)
            case .math(let latex, let raw):
                var allocated = false
                while nextScalarValue <= 0xF8FF {
                    if let scalar = Unicode.Scalar(nextScalarValue), !existingScalars.contains(scalar) {
                        nextScalarValue += 1
                        placeholderMap[scalar] = (latex: latex, raw: raw)
                        combined.unicodeScalars.append(scalar)
                        allocated = true
                        break
                    }
                    nextScalarValue += 1
                }
                if !allocated {
                    combined.append(raw)
                }
            }
        }

        let parsed = inlineMarkdown(combined)
        let scalars = parsed.unicodeScalars
        var runs: [InlineRun] = []
        for run in parsed.runs {
            var chunkStart = run.range.lowerBound
            var cursor = run.range.lowerBound
            while cursor < run.range.upperBound {
                let scalar = scalars[cursor]
                if let math = placeholderMap[scalar] {
                    if chunkStart < cursor {
                        let slice = String(String.UnicodeScalarView(scalars[chunkStart..<cursor]))
                        runs.append(.attributed(AttributedString(slice, attributes: run.attributes)))
                    }
                    runs.append(.math(latex: math.latex, raw: math.raw, link: run.link))
                    cursor = scalars.index(after: cursor)
                    chunkStart = cursor
                } else {
                    cursor = scalars.index(after: cursor)
                }
            }
            if chunkStart < run.range.upperBound {
                let slice = String(String.UnicodeScalarView(scalars[chunkStart..<run.range.upperBound]))
                runs.append(.attributed(AttributedString(slice, attributes: run.attributes)))
            }
        }
        return runs
    }

    var body: some View {
        let runs = Self.inlineRuns(in: text)
        if runs.count == 1, case .attributed(let attributed) = runs[0] {
            Text(sized(attributed))
                .font(font)
                .foregroundStyle(isMuted ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
        } else if runs.count == 1, case .math(let latex, let raw, let url?) = runs[0] {
            Link(destination: url) {
                mathText(latex: latex, raw: raw).modifier(BrowserAskInlineMathOverlay(color: .accentColor))
            }
            .font(font)
            .fixedSize(horizontal: false, vertical: true)
        } else {
            runs.reduce(Text("")) { partial, run in
                switch run {
                case .attributed(let attributed):
                    partial + Text(sized(attributed))
                case .math(let latex, let raw, let url):
                    if let url {
                        partial + Text(Self.linkedMathFallback(latex: latex, raw: raw, link: url))
                    } else {
                        partial + mathText(latex: latex, raw: raw)
                    }
                }
            }
            .modifier(BrowserAskInlineMathOverlay(color: isMuted ? .secondary : .primary))
            .font(font)
            .foregroundStyle(isMuted ? .secondary : .primary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func mathText(latex: String, raw: String) -> Text {
        BrowserAskInlineFormula(latex, fontSize: mathFontSize)?.room ?? Text(verbatim: raw)
    }
}

/// A formula within a sentence. The text leaves room for it, and `BrowserAskInlineMathOverlay` lays the formula there: a
/// picture inside text is always drawn as pixels first, which blurs wherever it doesn't land on whole ones.
struct BrowserAskInlineFormula: TextAttribute {
    /// The formula as the library sets it.
    let latex: String
    let font: Math.Font
    let size: CGSize
    let descent: CGFloat

    /// Nothing for what isn't a formula.
    init?(_ raw: String, fontSize: CGFloat) {
        let formula = BrowserAskDisplayMathBlock.prepareForSwiftUIMath(BrowserAskDisplayMathBlock.normalize(raw))
        latex = BrowserAskDisplayMathBlock.unbroken(formula)
        font = Math.Font(name: .latinModern, size: fontSize)
        let bounds = Math.typographicBounds(for: latex, fitting: .unspecified, font: font, style: .text)
        guard bounds.width > 0.5, bounds.size.height > 0.5 else { return nil }
        size = CGSize(width: bounds.width + 2, height: bounds.size.height)
        // The cell that keeps it whole hangs it from its middle, so where its letters stand comes from the formula alone.
        let bare = Math.typographicBounds(for: formula, fitting: .unspecified, font: font, style: .text)
        descent = bare.descent + (bounds.size.height - bare.size.height) / 2
    }

    var room: Text {
        Text(Image(size: size) { _ in }).baselineOffset(-descent).customAttribute(self)
    }
}

private struct BrowserAskInlineMathOverlay: ViewModifier {
    let color: Color

    private struct Placed: Identifiable {
        let id: Int
        let formula: BrowserAskInlineFormula
        let center: CGPoint
    }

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
        var placed: [Placed] = []
        for text in layouts {
            let origin = proxy[text.origin]
            for run in text.layout.flatMap(Array.init) {
                guard let formula = run[BrowserAskInlineFormula.self] else { continue }
                let bounds = run.typographicBounds.rect
                placed.append(
                    Placed(
                        id: placed.count, formula: formula,
                        center: CGPoint(x: origin.x + bounds.midX, y: origin.y + bounds.midY)))
            }
        }
        return placed
    }
}

/// A formula in one of Ask's texts, kept as shapes and drawn as such, so it is sharp wherever it lands.
@MainActor
final class BrowserAskFormulaAttachment: NSTextAttachment {
    // MARK: - Static Variables

    private static let cache: NSCache<NSString, BrowserAskFormulaAttachment> = {
        let cache = NSCache<NSString, BrowserAskFormulaAttachment>()
        cache.countLimit = 512
        return cache
    }()

    // MARK: - Variables

    nonisolated(unsafe) private(set) var shapes: CGPDFPage?

    // MARK: - Actions

    /// The formula `raw` spells, or nothing for what isn't one.
    static func named(_ raw: String, fontSize: CGFloat, color: Color, colorScheme: ColorScheme)
        -> BrowserAskFormulaAttachment?
    {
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
        // The text keeps room for it, and `OrbitAskTextLayout` draws it there.
        #if os(macOS)
            attachment.image = NSImage(size: formula.size)
        #else
            attachment.image = UIImage()
        #endif
        attachment.bounds = CGRect(origin: CGPoint(x: 0, y: -formula.descent), size: formula.size)
        cache.setObject(attachment, forKey: key)
        return attachment
    }
}
