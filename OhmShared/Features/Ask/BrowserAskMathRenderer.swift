import SwiftUI
@_spi(Textual) import SwiftUIMath

#if os(macOS)
    import AppKit
    private typealias PlatformMathImage = NSImage
#else
    import UIKit
    private typealias PlatformMathImage = UIImage
#endif

/// Parses Markdown text into blocks including display math (`$$...$$`, `\[...\]`)
/// and splits inline paragraphs into Markdown spans and inline LaTeX spans (`$...$`, `\(...\)`),
/// ignoring code fences and inline code spans and avoiding false positives on currency (`$5`).
enum BrowserAskMathParser {
    enum Block: Hashable {
        case paragraph(String)
        case heading(String)
        case code(language: String?, code: String)
        case displayMath(String)
    }

    enum InlineSegment: Hashable {
        case markdown(String)
        case math(String, raw: String)
    }

    static func blocks(in text: String) -> [Block] {
        var result: [Block] = []
        var paragraph: [String] = []
        var code: (language: String?, lines: [String])?
        var mathBlock: (closing: String, lines: [String])?

        func endParagraph() {
            if !paragraph.isEmpty {
                result.append(.paragraph(paragraph.joined(separator: "\n")))
                paragraph = []
            }
        }

        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if let openCode = code {
                if trimmed.hasPrefix("```") {
                    result.append(.code(language: openCode.language, code: openCode.lines.joined(separator: "\n")))
                    code = nil
                } else {
                    code?.lines.append(line)
                }
                continue
            }

            if let openMath = mathBlock {
                if trimmed == openMath.closing {
                    let body = openMath.lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !body.isEmpty { result.append(.displayMath(body)) }
                    mathBlock = nil
                } else if trimmed.hasSuffix(openMath.closing) {
                    let prefix = String(trimmed.dropLast(openMath.closing.count))
                    var lines = openMath.lines
                    if !prefix.isEmpty { lines.append(prefix) }
                    let body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !body.isEmpty { result.append(.displayMath(body)) }
                    mathBlock = nil
                } else {
                    mathBlock?.lines.append(line)
                }
                continue
            }

            if trimmed.hasPrefix("```") {
                endParagraph()
                let language = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
                code = (language.isEmpty ? nil : language, [])
            } else if trimmed.hasPrefix("$$") {
                endParagraph()
                let afterOpen = String(trimmed.dropFirst(2))
                if afterOpen.hasSuffix("$$"), afterOpen.count >= 2 {
                    let inner = String(afterOpen.dropLast(2)).trimmingCharacters(in: .whitespaces)
                    if !inner.isEmpty { result.append(.displayMath(inner)) }
                } else {
                    var lines: [String] = []
                    let first = afterOpen.trimmingCharacters(in: .whitespaces)
                    if !first.isEmpty { lines.append(first) }
                    mathBlock = ("$$", lines)
                }
            } else if trimmed.hasPrefix("\\[") {
                endParagraph()
                let afterOpen = String(trimmed.dropFirst(2))
                if afterOpen.hasSuffix("\\]") {
                    let inner = String(afterOpen.dropLast(2)).trimmingCharacters(in: .whitespaces)
                    if !inner.isEmpty { result.append(.displayMath(inner)) }
                } else {
                    var lines: [String] = []
                    let first = afterOpen.trimmingCharacters(in: .whitespaces)
                    if !first.isEmpty { lines.append(first) }
                    mathBlock = ("\\]", lines)
                }
            } else if trimmed.isEmpty {
                endParagraph()
            } else if trimmed.hasPrefix("#") {
                endParagraph()
                result.append(
                    .heading(String(trimmed.drop(while: { $0 == "#" })).trimmingCharacters(in: .whitespaces)))
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                let indent = line.prefix(while: { $0 == " " })
                paragraph.append("\(indent)• \(trimmed.dropFirst(2))")
            } else {
                paragraph.append(line)
            }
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
                if j > start, !chars[j - 1].isWhitespace {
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
        let lines = Self.renderableLines(from: latex, font: font, maxWidth: availableWidth)
        Group {
            if !lines.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        let overflows = line.width > availableWidth
                        ScrollView(.horizontal, showsIndicators: false) {
                            Math(line.expr)
                                .mathTypesettingStyle(.display)
                                .mathFont(font)
                                .foregroundStyle(.primary)
                                .padding(.vertical, 2)
                                .padding(.trailing, overflows ? 28 : 0)
                                .frame(minWidth: line.width, alignment: .leading)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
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
                    }
                }
                .accessibilityLabel(Text(verbatim: latex))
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

    private struct RenderLine {
        let expr: String
        let width: CGFloat
    }

    /// Tries rendering `latex` whole first; if it overflows `maxWidth`, splits at top-level
    /// equation separators (`,\quad`, `,\;`, `, `, etc.) outside `\begin{...}...\end{...}`
    /// and `{...}` / `(...)` groups so multi-equation display lines stack cleanly.
    private static func renderableLines(from raw: String, font: Math.Font, maxWidth: CGFloat) -> [RenderLine] {
        let normalized = normalize(raw)
        let whole = Math.typographicBounds(for: normalized, fitting: .unspecified, font: font, style: .display)
        if whole.width > 0.5, whole.size.height > 0.5 {
            if whole.width > maxWidth {
                let stacked = splitTopLevelQuadSeparators(normalized)
                if stacked.count > 1 {
                    let rendered: [RenderLine] = stacked.compactMap { piece in
                        let cleaned = normalize(piece)
                        let b = Math.typographicBounds(for: cleaned, fitting: .unspecified, font: font, style: .display)
                        guard b.width > 0.5, b.size.height > 0.5 else { return nil }
                        return RenderLine(expr: cleaned, width: b.width)
                    }
                    if rendered.count == stacked.count {
                        return rendered
                    }
                }
            }
            return [RenderLine(expr: normalized, width: whole.width)]
        }
        // Fallback: split top-level lines (ignoring `\\` inside `\begin{...}...\end{...}`).
        let pieces = splitTopLevelEquations(normalized)
        guard pieces.count > 1 else { return [] }
        let rendered: [RenderLine] = pieces.compactMap { piece in
            let cleaned = normalize(piece)
            let b = Math.typographicBounds(for: cleaned, fitting: .unspecified, font: font, style: .display)
            guard b.width > 0.5, b.size.height > 0.5 else { return nil }
            return RenderLine(expr: cleaned, width: b.width)
        }
        return rendered.count == pieces.count ? rendered : []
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
        if out.hasPrefix("\\begin{aligned}"), out.hasSuffix("\\end{aligned}") {
            out = String(out.dropFirst("\\begin{aligned}".count).dropLast("\\end{aligned}".count))
                .replacingOccurrences(of: "&=", with: "=")
                .trimmingCharacters(in: .whitespacesAndNewlines)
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
    let text: String
    var font: Font = .system(size: 13.5)
    var mathFontSize: CGFloat = 14

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    private static func inlineMarkdown(_ text: String) -> AttributedString {
        if let parsed = try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return parsed
        }
        return AttributedString(text)
    }

    var body: some View {
        let segments = BrowserAskMathParser.inlineSegments(in: text)
        if segments.allSatisfy({ if case .markdown = $0 { true } else { false } }) {
            Text(Self.inlineMarkdown(text))
                .font(font)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            segments.reduce(Text("")) { partial, segment in
                switch segment {
                case .markdown(let md):
                    partial + Text(Self.inlineMarkdown(md))
                case .math(let latex, let raw):
                    if let rendered = BrowserAskInlineMathCache.shared.render(
                        latex: latex,
                        fontSize: mathFontSize,
                        colorScheme: colorScheme,
                        scale: displayScale
                    ) {
                        #if os(macOS)
                            partial + Text(Image(nsImage: rendered.image)).baselineOffset(-rendered.descent)
                        #else
                            partial + Text(Image(uiImage: rendered.image)).baselineOffset(-rendered.descent)
                        #endif
                    } else {
                        partial + Text(verbatim: raw)
                    }
                }
            }
            .font(font)
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Shared cross-platform Orbit Markdown + offline KaTeX + native Swift Charts + sandboxed visual renderer.
/// - Plain prose without math/tables/visuals renders via zero-overhead native SwiftUI (0 WebKit helpers at State-0).
/// - Replies containing `ohm-chart` JSON render natively via Apple's Swift Charts framework.
/// - Replies containing `ohm-visual`, `svg`, or `mermaid` render in strictly sandboxed zero-network cards.
/// - Replies containing LaTeX math or Markdown tables render through bundled offline KaTeX 0.16.22.
struct OrbitAskMarkdownView: View {
    let text: String
    var bodyFont: Font = .system(size: 14)
    var mathFontSize: CGFloat = 14.5
    var useSerif: Bool = false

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
                            mathFontSize: mathFontSize,
                            useSerif: useSerif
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
                mathFontSize: mathFontSize,
                useSerif: useSerif
            )
        }
    }
}

private struct OrbitAskMarkdownChunkView: View {
    let text: String
    let bodyFont: Font
    let mathFontSize: CGFloat
    let useSerif: Bool

    private var needsKaTeX: Bool {
        OrbitKaTeXDetector.containsMath(text) || text.contains("\n|")
    }

    var body: some View {
        if needsKaTeX {
            OrbitKaTeXMarkdownView(
                text: text,
                fontSize: mathFontSize,
                useSerif: useSerif
            )
        } else {
            let blocks = BrowserAskMathParser.blocks(in: text)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                    switch block {
                    case .heading(let title):
                        Text(verbatim: title)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.primary)
                            .padding(.top, 4)
                            .fixedSize(horizontal: false, vertical: true)
                    case .paragraph(let body):
                        if body.hasPrefix("> ") {
                            let quoteText = body.split(separator: "\n", omittingEmptySubsequences: false)
                                .map { line -> String in
                                    let s = String(line)
                                    return s.hasPrefix("> ") ? String(s.dropFirst(2)) : s
                                }
                                .joined(separator: "\n")
                            BrowserAskRichParagraph(text: quoteText, font: bodyFont, mathFontSize: mathFontSize)
                                .foregroundStyle(.secondary)
                                .padding(.leading, 12)
                                .padding(.vertical, 4)
                                .overlay(alignment: .leading) {
                                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                        .fill(Color.primary.opacity(0.22))
                                        .frame(width: 2.5)
                                }
                        } else {
                            BrowserAskRichParagraph(text: body, font: bodyFont, mathFontSize: mathFontSize)
                        }
                    case .displayMath(let latex):
                        BrowserAskDisplayMathBlock(latex: latex, fontSize: mathFontSize + 1)
                    case .code(let language, let code):
                        OrbitAskCodeBlockView(language: language, code: code)
                    }
                }
            }
            .textSelection(.enabled)
        }
    }
}

private struct OrbitAskCodeBlockView: View {
    let language: String?
    let code: String

    @State private var copied = false

    private var displayLanguage: String {
        let trimmed = language?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "code" : trimmed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(verbatim: displayLanguage)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                #if os(macOS)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(code, forType: .string)
                        copied = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            copied = false
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 10))
                            Text(copied ? "Copied" : "Copy")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                #endif
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background {
                Rectangle().fill(Color.primary.opacity(0.035))
            }

            Rectangle()
                .fill(Color.primary.opacity(0.08))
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
                .fill(Color.primary.opacity(0.045))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

@MainActor
private final class BrowserAskInlineMathCache {
    static let shared = BrowserAskInlineMathCache()

    final class Entry {
        let image: PlatformMathImage
        let descent: CGFloat

        init(image: PlatformMathImage, descent: CGFloat) {
            self.image = image
            self.descent = descent
        }
    }

    private let cache: NSCache<NSString, Entry> = {
        let c = NSCache<NSString, Entry>()
        c.countLimit = 256
        return c
    }()

    func render(latex: String, fontSize: CGFloat, colorScheme: ColorScheme, scale: CGFloat) -> Entry? {
        let key =
            "\(latex)|\(Int((fontSize * 10).rounded()))|\(colorScheme == .dark ? "d" : "l")|\(Int(scale.rounded()))"
            as NSString
        if let hit = cache.object(forKey: key) {
            return hit
        }

        let normalized = BrowserAskDisplayMathBlock.normalize(latex)
        let mathFont = Math.Font(name: .latinModern, size: fontSize)
        let bounds = Math.typographicBounds(for: normalized, fitting: .unspecified, font: mathFont, style: .text)
        guard bounds.width > 0.5, bounds.size.height > 0.5 else { return nil }

        let color: Color = colorScheme == .dark ? .white.opacity(0.92) : .black.opacity(0.88)
        let view = Math(normalized)
            .mathTypesettingStyle(.text)
            .mathFont(mathFont)
            .foregroundStyle(color)
            .padding(.horizontal, 1)
            .environment(\.colorScheme, colorScheme)

        let renderer = ImageRenderer(content: view)
        renderer.scale = max(2.0, scale)
        #if os(macOS)
            guard let image = renderer.nsImage else { return nil }
        #else
            guard let image = renderer.uiImage else { return nil }
        #endif
        let entry = Entry(image: image, descent: bounds.descent)
        cache.setObject(entry, forKey: key)
        return entry
    }
}
