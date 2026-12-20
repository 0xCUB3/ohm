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
        case code(language: String?, code: String)
        case displayMath(String)
        case table(headers: [String], alignments: [TableAlignment], rows: [[String]])
        case divider
    }

    enum InlineSegment: Hashable {
        case markdown(String)
        case math(String, raw: String)
    }

    static func isQuoteLine(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return trimmed == ">" || trimmed.hasPrefix("> ")
    }

    static func blocks(in text: String) -> [Block] {
        var result: [Block] = []
        var paragraph: [String] = []
        var code: (marker: Character, length: Int, language: String?, lines: [String])?
        var mathBlock: (closing: String, lines: [String])?
        let lines = text.components(separatedBy: "\n")
        var lineIndex = 0

        func endParagraph() {
            if !paragraph.isEmpty {
                result.append(.paragraph(paragraph.joined(separator: "\n")))
                paragraph = []
            }
        }

        let bareDisplayEnvs: Set<String> = [
            "equation", "equation*", "align", "align*", "aligned",
            "gather", "gather*", "gathered", "multline", "multline*",
        ]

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
                if trimmed == openMath.closing {
                    var mathLines = openMath.lines
                    if openMath.closing.hasPrefix("\\end{") {
                        mathLines.append(trimmed)
                    }
                    let body = mathLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !body.isEmpty { result.append(.displayMath(body)) }
                    mathBlock = nil
                } else if trimmed.hasSuffix(openMath.closing) {
                    var mathLines = openMath.lines
                    if openMath.closing.hasPrefix("\\end{") {
                        mathLines.append(trimmed)
                    } else {
                        let prefix = String(trimmed.dropLast(openMath.closing.count))
                        if !prefix.isEmpty { mathLines.append(prefix) }
                    }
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

            if isHorizontalRule(trimmed) {
                endParagraph()
                result.append(.divider)
            } else if trimmed.hasPrefix("$$") {
                endParagraph()
                let afterOpen = String(trimmed.dropFirst(2))
                if let closeRange = afterOpen.range(of: "$$"), closeRange.upperBound == afterOpen.endIndex {
                    let inner = String(afterOpen[..<closeRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                    if !inner.isEmpty { result.append(.displayMath(inner)) }
                } else if afterOpen.contains("$$"), let inlineSplit = splitInlineDisplayMath(line) {
                    result.append(contentsOf: inlineSplit)
                } else {
                    var mathLines: [String] = []
                    let first = afterOpen.trimmingCharacters(in: .whitespaces)
                    if !first.isEmpty { mathLines.append(first) }
                    mathBlock = ("$$", mathLines)
                }
            } else if trimmed.hasPrefix("\\[") {
                endParagraph()
                let afterOpen = String(trimmed.dropFirst(2))
                if let closeRange = afterOpen.range(of: "\\]"), closeRange.upperBound == afterOpen.endIndex {
                    let inner = String(afterOpen[..<closeRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                    if !inner.isEmpty { result.append(.displayMath(inner)) }
                } else if afterOpen.contains("\\]"), let inlineSplit = splitInlineDisplayMath(line) {
                    result.append(contentsOf: inlineSplit)
                } else {
                    var mathLines: [String] = []
                    let first = afterOpen.trimmingCharacters(in: .whitespaces)
                    if !first.isEmpty { mathLines.append(first) }
                    mathBlock = ("\\]", mathLines)
                }
            } else if let envName = leadingBareDisplayEnvironment(trimmed, allowed: bareDisplayEnvs) {
                endParagraph()
                let closing = "\\end{\(envName)}"
                if trimmed.contains(closing) {
                    result.append(.displayMath(trimmed))
                } else {
                    mathBlock = (closing, [trimmed])
                }
            } else if let inlineSplit = splitInlineDisplayMath(line) {
                endParagraph()
                for part in inlineSplit {
                    result.append(part)
                }
            } else if trimmed.isEmpty {
                endParagraph()
            } else if let heading = parseHeading(trimmed) {
                endParagraph()
                result.append(.heading(level: heading.level, text: heading.text))
            } else if isQuoteLine(trimmed) {
                if let last = paragraph.last, !isQuoteLine(last) { endParagraph() }
                paragraph.append(trimmed)
            } else {
                if let last = paragraph.last, isQuoteLine(last) { endParagraph() }
                if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                    let indent = line.prefix(while: { $0 == " " })
                    paragraph.append("\(indent)• \(trimmed.dropFirst(2))")
                } else {
                    paragraph.append(line)
                }
            }
            lineIndex += 1
        }

        if let openCode = code {
            result.append(.code(language: openCode.language, code: openCode.lines.joined(separator: "\n")))
        }
        if let openMath = mathBlock {
            // Unclosed display math while streaming: render cleanly as raw text until closed.
            let body = openMath.lines.joined(separator: "\n")
            if !body.isEmpty { paragraph.append(body) }
        }
        endParagraph()
        return result
    }

    private static func codeFenceMarker(in trimmed: String) -> (character: Character, length: Int)? {
        guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
        let length = trimmed.prefix(while: { $0 == first }).count
        guard length >= 3 else { return nil }
        return (first, length)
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
                var ticks = 0
                while i + ticks < chars.count, chars[i + ticks] == "`" { ticks += 1 }
                let start = i
                i += ticks
                while i < chars.count {
                    if chars[i] == "`" {
                        var closeTicks = 0
                        while i + closeTicks < chars.count, chars[i + closeTicks] == "`" { closeTicks += 1 }
                        i += closeTicks
                        if closeTicks == ticks { break }
                    } else {
                        i += 1
                    }
                }
                buffer.append(contentsOf: chars[start..<i])
                continue
            }

            if i + 1 < chars.count,
                (chars[i] == "$" && chars[i + 1] == "$") || (chars[i] == "\\" && chars[i + 1] == "[")
            {
                let isDollar = chars[i] == "$"
                let closeA: Character = isDollar ? "$" : "\\"
                let closeB: Character = isDollar ? "$" : "]"
                var j = i + 2
                var closeIdx: Int?
                while j + 1 < chars.count {
                    if chars[j] == closeA && chars[j + 1] == closeB {
                        closeIdx = j
                        break
                    }
                    j += 1
                }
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
        var openBacktickCount = 0
        var inInlineMath = false
        var i = 0
        while i < chars.count {
            if openBacktickCount > 0 {
                if chars[i] == "`" {
                    var ticks = 0
                    while i + ticks < chars.count, chars[i + ticks] == "`" { ticks += 1 }
                    current.append(contentsOf: chars[i..<(i + ticks)])
                    i += ticks
                    if ticks == openBacktickCount {
                        openBacktickCount = 0
                    }
                } else {
                    current.append(chars[i])
                    i += 1
                }
                continue
            }

            if inInlineMath {
                if chars[i] == "\\", i + 1 < chars.count {
                    current.append(chars[i])
                    current.append(chars[i + 1])
                    i += 2
                    continue
                }
                current.append(chars[i])
                if chars[i] == "$" {
                    inInlineMath = false
                }
                i += 1
                continue
            }

            if chars[i] == "`" {
                var ticks = 0
                while i + ticks < chars.count, chars[i + ticks] == "`" { ticks += 1 }
                if hasClosingBackticks(ticks, in: chars, from: i + ticks) {
                    openBacktickCount = ticks
                }
                current.append(contentsOf: chars[i..<(i + ticks)])
                i += ticks
                continue
            }

            if chars[i] == "$", i + 1 < chars.count, chars[i + 1] != "$",
                findClosingDollarMath(in: chars, from: i + 1) != nil
            {
                inInlineMath = true
                current.append("$")
                i += 1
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

    private static func hasClosingBackticks(_ count: Int, in chars: [Character], from start: Int) -> Bool {
        var j = start
        while j < chars.count {
            if chars[j] == "`" {
                var run = 0
                while j + run < chars.count, chars[j + run] == "`" { run += 1 }
                if run == count { return true }
                j += run
            } else {
                j += 1
            }
        }
        return false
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
                var tickCount = 0
                while i + tickCount < chars.count, chars[i + tickCount] == "`" { tickCount += 1 }
                let start = i
                i += tickCount
                var foundClose = false
                while i < chars.count {
                    if chars[i] == "`" {
                        var closeTicks = 0
                        while i + closeTicks < chars.count, chars[i + closeTicks] == "`" { closeTicks += 1 }
                        if closeTicks == tickCount {
                            i += closeTicks
                            foundClose = true
                            break
                        }
                        i += closeTicks
                    } else {
                        i += 1
                    }
                }
                buffer.append(contentsOf: chars[start..<i])
                if !foundClose { break }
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
                        let overflows = line.width > availableWidth
                        HStack(alignment: .center, spacing: 12) {
                            ScrollView(.horizontal, showsIndicators: false) {
                                let mathView = Math(line.expr)
                                    .mathTypesettingStyle(.display)
                                    .mathFont(font)
                                    .foregroundStyle(.primary)
                                    .padding(.vertical, 2)
                                Group {
                                    if prepared.isBoxed {
                                        mathView
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .overlay {
                                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                    .strokeBorder(.secondary.opacity(0.6), lineWidth: 1)
                                            }
                                    } else {
                                        mathView
                                    }
                                }
                                .padding(.trailing, overflows ? 28 : 0)
                                .frame(
                                    minWidth: overflows ? line.width : availableWidth,
                                    alignment: overflows ? .leading : .center
                                )
                            }
                            .frame(maxWidth: .infinity, alignment: .center)
                            .mask {
                                if overflows {
                                    HStack(spacing: 0) {
                                        Rectangle()
                                        LinearGradient(
                                            colors: [.black, .clear],
                                            startPoint: .leading,
                                            endPoint: .trailing
                                        )
                                        .frame(width: 24)
                                    }
                                } else {
                                    Rectangle()
                                }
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
                if stacked.count > 1 {
                    let rendered: [RenderLine] = stacked.compactMap { piece in
                        let cleaned = prepareForSwiftUIMath(normalize(piece))
                        let b = Math.typographicBounds(for: cleaned, fitting: .unspecified, font: font, style: .display)
                        guard b.width > 0.5, b.size.height > 0.5 else { return nil }
                        return RenderLine(expr: cleaned, width: b.width)
                    }
                    if rendered.count == stacked.count {
                        return rendered
                    }
                }
            }
            return [RenderLine(expr: prepared, width: whole.width)]
        }
        // Fallback: unwrap multi-column aligned environments (>2 columns) or split top-level lines.
        let unwrapped = unwrapAlignedEnvironment(prepared)
        let pieces = splitTopLevelEquations(unwrapped)
        guard !pieces.isEmpty else { return [] }
        let rendered: [RenderLine] = pieces.compactMap { piece in
            let cleaned = prepareForSwiftUIMath(normalize(piece))
            let b = Math.typographicBounds(for: cleaned, fitting: .unspecified, font: font, style: .display)
            guard b.width > 0.5, b.size.height > 0.5 else { return nil }
            return RenderLine(expr: cleaned, width: b.width)
        }
        return rendered.count == pieces.count ? rendered : []
    }

    /// Translates KaTeX/AMS environments and macros (`align`, `align*`, `equation`,
    /// `gather*`, `gathered`, `dcases`, `array`, `\operatorname`, `\boldsymbol`, nested `\boxed`)
    /// into exact equivalents that SwiftUIMath typesets natively.
    static func prepareForSwiftUIMath(_ raw: String) -> String {
        var out = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        // Unwrap equation / equation* / multline / multline* environments.
        for env in ["equation*", "equation", "multline*", "multline"] {
            let open = "\\begin{\(env)}"
            let close = "\\end{\(env)}"
            if out.hasPrefix(open), out.hasSuffix(close) {
                out = String(out.dropFirst(open.count).dropLast(close.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        // Map AMS environment aliases to SwiftUIMath's native table environments.
        let envAliases: [(String, String)] = [
            ("align*", "aligned"),
            ("align", "aligned"),
            ("gather*", "gather"),
            ("gathered", "gather"),
            ("dcases", "cases"),
            ("rcases", "cases"),
        ]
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
                if i < text.endIndex, text[i] == "{" {
                    var depth = 0
                    while i < text.endIndex {
                        let c = text[i]
                        i = text.index(after: i)
                        if c == "{" {
                            depth += 1
                        } else if c == "}" {
                            depth -= 1
                            if depth == 0 { break }
                        }
                    }
                }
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

        let commaSeparators = [
            ",\\qquad", ", \\qquad",
            ",\\quad", ", \\quad",
            ",\\;", ", \\;",
            ",\\:", ", \\:",
            ",\\ ", ", \\ ",
            ",~", ", ~",
        ]
        let bareQuadSeparators = ["\\qquad", "\\quad"]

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
            if ch == "{" {
                braceDepth += 1
                current.append(ch)
                i = text.index(after: i)
                continue
            }
            if ch == "}" {
                braceDepth = max(0, braceDepth - 1)
                current.append(ch)
                i = text.index(after: i)
                continue
            }
            if ch == "(" || ch == "[" {
                parenDepth += 1
                current.append(ch)
                i = text.index(after: i)
                continue
            }
            if ch == ")" || ch == "]" {
                parenDepth = max(0, parenDepth - 1)
                current.append(ch)
                i = text.index(after: i)
                continue
            }
            if envDepth == 0 && braceDepth == 0 && parenDepth == 0 {
                if let sep = commaSeparators.first(where: { matches($0) }) {
                    let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { parts.append(trimmed) }
                    current = ""
                    i = text.index(i, offsetBy: sep.count)
                    continue
                }
                if let sep = bareQuadSeparators.first(where: { matches($0) }) {
                    let nextIdx = text.index(i, offsetBy: sep.count)
                    let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                    let remainder = String(text[nextIdx...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.contains("="), remainder.contains("=") {
                        parts.append(trimmed)
                        current = ""
                        i = nextIdx
                        continue
                    }
                }
                if ch == "," {
                    let nextIdx = text.index(after: i)
                    if nextIdx < text.endIndex, text[nextIdx].isWhitespace {
                        let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                        let remainder = String(text[nextIdx...]).trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed.contains("="), remainder.contains("=") {
                            parts.append(trimmed)
                            current = ""
                            i = nextIdx
                            continue
                        }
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
        let matrixEnvs: Set<String> = [
            "matrix", "pmatrix", "bmatrix", "Bmatrix", "vmatrix", "Vmatrix", "smallmatrix", "array", "cases",
        ]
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
                        var depth = 0
                        while i < text.endIndex {
                            let c = text[i]
                            out.append(c)
                            i = text.index(after: i)
                            if c == "{" {
                                depth += 1
                            } else if c == "}" {
                                depth -= 1
                                if depth == 0 { break }
                            }
                        }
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

    private static func splitTopLevelEquations(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        var envDepth = 0
        let lines = text.components(separatedBy: "\n")
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            let begins = trimmed.components(separatedBy: "\\begin{").count - 1
            let ends = trimmed.components(separatedBy: "\\end{").count - 1
            if !current.isEmpty { current.append(" ") }
            current.append(trimmed)
            envDepth = max(0, envDepth + begins - ends)
            if envDepth == 0 {
                var piece = current.trimmingCharacters(in: .whitespaces)
                if piece.hasSuffix("\\\\") { piece = String(piece.dropLast(2)) }
                if piece.hasSuffix(",") || piece.hasSuffix(".") {
                    // Keep trailing punctuation attached cleanly unless separating equations.
                }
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

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    static func inlineMarkdown(_ text: String) -> AttributedString {
        if let parsed = try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return parsed
        }
        return AttributedString(text)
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
            Text(attributed)
                .font(font)
                .foregroundStyle(isMuted ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
        } else if runs.count == 1, case .math(let latex, let raw, let url?) = runs[0] {
            Link(destination: url) {
                mathText(latex: latex, raw: raw)
            }
            .font(font)
            .fixedSize(horizontal: false, vertical: true)
        } else {
            runs.reduce(Text("")) { partial, run in
                switch run {
                case .attributed(let attributed):
                    partial + Text(attributed)
                case .math(let latex, let raw, let url):
                    if let url {
                        partial + Text(Self.linkedMathFallback(latex: latex, raw: raw, link: url))
                    } else {
                        partial + mathText(latex: latex, raw: raw)
                    }
                }
            }
            .font(font)
            .foregroundStyle(isMuted ? .secondary : .primary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func mathText(latex: String, raw: String) -> Text {
        if let rendered = BrowserAskInlineMathCache.shared.render(
            latex: latex,
            fontSize: mathFontSize,
            colorScheme: colorScheme,
            scale: displayScale,
            isMuted: isMuted
        ) {
            return Text(rendered.image).baselineOffset(-rendered.descent)
        }
        return Text(verbatim: raw)
    }
}

/// Shared cross-platform Orbit Markdown + native SwiftUIMath + native Grid tables + Swift Charts renderer.
/// - Prose, LaTeX math, and Markdown tables render 100% natively in SwiftUI (zero WebKit helpers).
/// - Replies containing `ohm-chart` JSON render natively via Apple's Swift Charts framework.
/// - Replies containing `ohm-visual`, `svg`, or `mermaid` render in strictly sandboxed zero-network cards.
struct OrbitAskMarkdownView: View {
    let text: String
    var bodyFont: Font = .system(size: 14)
    var mathFontSize: CGFloat = 14.5

    var body: some View {
        if OrbitAskRichBlockParser.containsRichVisual(text) {
            let segments = OrbitAskRichBlockParser.parse(text)
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                    switch segment {
                    case .markdown(let chunk):
                        OrbitAskMarkdownChunkView(
                            text: chunk,
                            bodyFont: bodyFont,
                            mathFontSize: mathFontSize
                        )
                    case .chart(let spec, let rawJSON):
                        OrbitAskChartCard(spec: spec, rawJSON: rawJSON)
                    case .visual(let kind, let source):
                        OrbitAskVisualCard(kind: kind, source: source)
                    }
                }
            }
        } else {
            OrbitAskMarkdownChunkView(
                text: text,
                bodyFont: bodyFont,
                mathFontSize: mathFontSize
            )
        }
    }
}

private struct OrbitAskMarkdownChunkView: View {
    let text: String
    let bodyFont: Font
    let mathFontSize: CGFloat

    var body: some View {
        let blocks = BrowserAskMathParser.blocks(in: text)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let level, let title):
                    let headingSize: CGFloat = level <= 1 ? 17 : (level == 2 ? 15.5 : 14.5)
                    BrowserAskRichParagraph(
                        text: title,
                        font: .system(size: headingSize, weight: .semibold),
                        mathFontSize: headingSize
                    )
                    .padding(.top, level <= 2 ? 6 : 4)
                case .divider:
                    Divider()
                        .padding(.vertical, 4)
                case .paragraph(let body):
                    let firstLine =
                        body.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first
                        .map(String.init) ?? ""
                    if BrowserAskMathParser.isQuoteLine(firstLine) {
                        let quoteText = body.split(separator: "\n", omittingEmptySubsequences: false)
                            .map { line -> String in
                                let s = String(line)
                                if s.hasPrefix("> ") { return String(s.dropFirst(2)) }
                                if s == ">" { return "" }
                                return s
                            }
                            .joined(separator: "\n")
                        BrowserAskRichParagraph(
                            text: quoteText,
                            font: bodyFont,
                            mathFontSize: mathFontSize,
                            isMuted: true
                        )
                        .padding(.leading, 12)
                        .padding(.vertical, 4)
                        .overlay(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                .fill(.quaternary)
                                .frame(width: 2.5)
                        }
                    } else {
                        BrowserAskRichParagraph(text: body, font: bodyFont, mathFontSize: mathFontSize)
                    }
                case .displayMath(let latex):
                    BrowserAskDisplayMathBlock(latex: latex, fontSize: mathFontSize + 1)
                case .code(let language, let code):
                    OrbitAskCodeBlockView(language: language, code: code)
                case .table(let headers, let alignments, let rows):
                    OrbitAskMarkdownTableView(
                        headers: headers,
                        alignments: alignments,
                        rows: rows,
                        bodyFont: bodyFont,
                        mathFontSize: mathFontSize
                    )
                }
            }
        }
        .textSelection(.enabled)
    }
}

private struct OrbitAskMarkdownTableView: View {
    let headers: [String]
    let alignments: [BrowserAskMathParser.TableAlignment]
    let rows: [[String]]
    let bodyFont: Font
    let mathFontSize: CGFloat

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(Array(headers.enumerated()), id: \.offset) { col, header in
                        let alignment = col < alignments.count ? alignments[col] : .leading
                        BrowserAskRichParagraph(
                            text: header,
                            font: bodyFont.weight(.semibold),
                            mathFontSize: mathFontSize
                        )
                        .multilineTextAlignment(alignment.textAlignment)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .gridColumnAlignment(alignment.horizontalAlignment)
                    }
                }
                .background(.quaternary)

                Rectangle()
                    .fill(.separator)
                    .frame(height: 0.5)
                    .gridCellUnsizedAxes(.horizontal)

                ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { col, cell in
                            let alignment = col < alignments.count ? alignments[col] : .leading
                            BrowserAskRichParagraph(
                                text: cell,
                                font: bodyFont,
                                mathFontSize: mathFontSize
                            )
                            .multilineTextAlignment(alignment.textAlignment)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .gridColumnAlignment(alignment.horizontalAlignment)
                        }
                    }

                    if rowIndex < rows.count - 1 {
                        Rectangle()
                            .fill(.separator)
                            .frame(height: 0.5)
                            .gridCellUnsizedAxes(.horizontal)
                    }
                }
            }
            .textSelection(.enabled)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(.separator, lineWidth: 0.5)
        }
    }
}

private struct OrbitAskCodeBlockView: View {
    let language: String?
    let code: String

    private var displayLanguage: String? {
        let trimmed = language?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if let displayLanguage {
                    Text(verbatim: displayLanguage)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                OrbitCopyButton(text: code, compact: true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background {
                Rectangle().fill(.quaternary)
            }

            Rectangle()
                .fill(.separator)
                .frame(height: 0.5)

            ScrollView(.horizontal, showsIndicators: false) {
                Text(verbatim: code)
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .padding(12)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.quaternary.opacity(0.45))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(.separator, lineWidth: 0.5)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

@MainActor
final class BrowserAskInlineMathCache {
    static let shared = BrowserAskInlineMathCache()

    final class Entry {
        let image: Image
        let descent: CGFloat

        init(image: Image, descent: CGFloat) {
            self.image = image
            self.descent = descent
        }
    }

    private final class CachedEntry {
        let entry: Entry?

        init(_ entry: Entry?) {
            self.entry = entry
        }
    }

    private let cache: NSCache<NSString, CachedEntry> = {
        let c = NSCache<NSString, CachedEntry>()
        c.countLimit = 256
        return c
    }()

    private(set) var renderAttemptCount = 0

    func render(
        latex: String,
        fontSize: CGFloat,
        colorScheme: ColorScheme,
        scale: CGFloat,
        isMuted: Bool = false
    ) -> Entry? {
        let tone = isMuted ? "m" : "p"
        let key =
            "\(latex)|\(Int((fontSize * 10).rounded()))|\(colorScheme == .dark ? "d" : "l")|\(tone)|\(Int(scale.rounded()))"
            as NSString
        if let hit = cache.object(forKey: key) {
            return hit.entry
        }

        renderAttemptCount += 1

        let normalized = BrowserAskDisplayMathBlock.prepareForSwiftUIMath(
            BrowserAskDisplayMathBlock.normalize(latex)
        )
        let mathFont = Math.Font(name: .latinModern, size: fontSize)
        let bounds = Math.typographicBounds(for: normalized, fitting: .unspecified, font: mathFont, style: .text)
        guard bounds.width > 0.5, bounds.size.height > 0.5 else {
            cache.setObject(CachedEntry(nil), forKey: key)
            return nil
        }

        #if os(macOS)
            let secondaryColor = Color(nsColor: .secondaryLabelColor)
        #else
            let secondaryColor = Color(uiColor: .secondaryLabel)
        #endif
        let color: Color =
            isMuted ? secondaryColor : (colorScheme == .dark ? .white.opacity(0.92) : .black.opacity(0.88))
        let view = Math(normalized)
            .mathTypesettingStyle(.text)
            .mathFont(mathFont)
            .foregroundStyle(color)
            .padding(.horizontal, 1)
            .environment(\.colorScheme, colorScheme)

        let renderer = ImageRenderer(content: view)
        renderer.scale = max(2.0, scale)
        guard let image = Self.renderImage(from: renderer) else {
            cache.setObject(CachedEntry(nil), forKey: key)
            return nil
        }
        let entry = Entry(image: image, descent: bounds.descent)
        cache.setObject(CachedEntry(entry), forKey: key)
        return entry
    }
}
