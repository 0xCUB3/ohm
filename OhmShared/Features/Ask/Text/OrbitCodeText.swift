import OhmCore
import SwiftUI

/// Sets code, a diff and what a command printed for `OrbitAskText`, in parts it keeps, so text that grows is only set
/// where it grew.
@MainActor
enum OrbitCodeText {
    // MARK: - Static Variables

    /// About how much one part holds, in bytes.
    private static let partLength = 6_000
    /// How far numbered lines keep from the edges, which their grounds reach.
    fileprivate static let margin: CGFloat = 12

    private static let colors: [OrbitCodeLanguage.Token: OrbitPlatformColor] = [
        .comment: .orbit(light: 0x6E7781, dark: 0x8B949E), .string: .orbit(light: 0x1A7F4B, dark: 0x7EC699),
        .keyword: .orbit(light: 0xA626A4, dark: 0xD58CE8), .number: .orbit(light: 0xB35900, dark: 0xE5A463),
        .type: .orbit(light: 0x0E7490, dark: 0x6CC7DB), .function: .orbit(light: 0x5B45D6, dark: 0xA99BFF),
        .key: .orbit(light: 0x0F5DB8, dark: 0x7FB8FF), .added: added, .removed: removed,
    ]
    static let added = OrbitPlatformColor.orbit(light: 0x1A7F37, dark: 0x5BD078)
    static let removed = OrbitPlatformColor.orbit(light: 0xC62A35, dark: 0xFF8A84)
    private static let addedGround = OrbitPlatformColor.orbit(light: 0x1A9F45, dark: 0x3FB950, alpha: 0.13)
    private static let removedGround = OrbitPlatformColor.orbit(light: 0xD93A45, dark: 0xF85149, alpha: 0.12)
    private static let gapGround = OrbitPlatformColor.orbit(light: 0x000000, dark: 0xFFFFFF, alpha: 0.04)
    /// A terminal's sixteen colors, but for the ground's own.
    private static let terminal: [OrbitPlatformColor] = [
        .orbit(light: 0x3A3A3C, dark: 0x8E8E93), .orbit(light: 0xC62A35, dark: 0xFF8A84),
        .orbit(light: 0x1A7F37, dark: 0x5BD078), .orbit(light: 0x8A6100, dark: 0xE3B341),
        .orbit(light: 0x0F5DB8, dark: 0x7FB8FF), .orbit(light: 0xA626A4, dark: 0xD58CE8),
        .orbit(light: 0x0E7490, dark: 0x6CC7DB), .orbit(light: 0x6E6E73, dark: 0xD1D1D6),
    ]

    private static let cache: NSCache<NSString, Parts> = {
        let cache = NSCache<NSString, Parts>()
        cache.totalCostLimit = 4_000_000
        return cache
    }()

    // MARK: - Types

    nonisolated struct LineSpan: Sendable {
        let token: OrbitCodeLanguage.Token
        let utf16Start: Int
        let utf16Length: Int
    }

    private final class Parts {
        let parts: [NSAttributedString]
        init(_ parts: [NSAttributedString]) { self.parts = parts }
    }

    // MARK: - Actions

    /// Splits document UTF-16 spans into per-line spans for newline-separated lines.
    nonisolated static func partition(spans: [OrbitCodeLanguage.Span], across lines: [String]) -> [[LineSpan]] {
        guard !spans.isEmpty else { return Array(repeating: [], count: lines.count) }
        var result: [[LineSpan]] = Array(repeating: [], count: lines.count)
        var spanIndex = 0
        var lineStart = 0
        for (index, line) in lines.enumerated() {
            let lineEnd = lineStart + line.utf16.count
            while spanIndex < spans.count {
                let span = spans[spanIndex]
                let spanStart = span.range.location
                let spanEnd = spanStart + span.range.length
                if spanEnd <= lineStart {
                    spanIndex += 1
                    continue
                }
                if spanStart >= lineEnd { break }
                let clippedStart = max(spanStart, lineStart)
                let clippedEnd = min(spanEnd, lineEnd)
                if clippedEnd > clippedStart {
                    result[index].append(
                        LineSpan(
                            token: span.token,
                            utf16Start: clippedStart - lineStart,
                            utf16Length: clippedEnd - clippedStart))
                }
                if spanEnd <= lineEnd { spanIndex += 1 } else { break }
            }
            lineStart = lineEnd + 1
        }
        return result
    }

    /// Applies per-line UTF-16 spans using the shared token palette.
    static func attributedLine(_ text: String, spans: [LineSpan], emptyFallback: String = "") -> AttributedString {
        var result = AttributedString(text.isEmpty ? emptyFallback : text)
        guard !text.isEmpty else { return result }
        let utf16 = text.utf16
        let utf16Count = utf16.count
        for span in spans {
            guard let color = colors[span.token] else { continue }
            let startOffset = max(0, min(span.utf16Start, utf16Count))
            let endOffset = max(startOffset, min(span.utf16Start + span.utf16Length, utf16Count))
            guard endOffset > startOffset,
                let utf16Start = utf16.index(utf16.startIndex, offsetBy: startOffset, limitedBy: utf16.endIndex),
                let utf16End = utf16.index(utf16.startIndex, offsetBy: endOffset, limitedBy: utf16.endIndex),
                let stringStart = String.Index(utf16Start, within: text),
                let stringEnd = String.Index(utf16End, within: text),
                let attrStart = AttributedString.Index(stringStart, within: result),
                let attrEnd = AttributedString.Index(stringEnd, within: result)
            else { continue }
            result[attrStart..<attrEnd].foregroundColor = Color(color)
        }
        return result
    }

    /// Highlights `lines` together in `language` and returns one `AttributedString` per line.
    static func attributedLines(_ lines: [String], in language: OrbitCodeLanguage) -> [AttributedString] {
        let spansByLine = partition(spans: language.spans(in: lines.joined(separator: "\n")), across: lines)
        return zip(lines, spansByLine).map { attributedLine($0, spans: $1) }
    }

    /// Drops cached attributed code, diffs, and terminal output under memory pressure.
    static func relieveMemoryPressure() {
        cache.removeAllObjects()
    }

    /// `code` in its language's colors, with line numbers from `firstLine` on when it has them.
    static func code(_ code: String, in language: OrbitCodeLanguage, size: CGFloat, firstLine: Int? = nil)
        -> [NSAttributedString]
    {
        let code = code.hasSuffix("\n") ? String(code.dropLast()) : code
        return cached("c\(language.id)|\(firstLine ?? -1)|\(size)|", code) {
            let text = plain(code, size: size)
            color(text, language.spans(in: code))
            if let firstLine {
                let count = code.utf16.count { $0 == 0x0A } + 1
                let numbers = Numbers(last: firstLine + count - 1, size: size)
                var line = firstLine
                eachLine(of: text) { range in
                    numbers.apply(to: text, range, "\(line)")
                    line += 1
                }
            }
            return [text]
        }
    }

    /// The changed lines of a file, on the ground that says what became of each.
    static func diff(_ change: AgentFileChange, size: CGFloat) -> [NSAttributedString] {
        cached("d\(size)|\(change.path)|", change.patch) {
            let lines = change.lines
            let joined = lines.map { $0.kind == .gap ? "⋯" : $0.text }.joined(separator: "\n")
            let text = plain(joined, size: size)
            color(text, OrbitCodeLanguage.ofFile(change.path).spans(in: joined))
            let numbers = Numbers(last: lines.lazy.compactMap { $0.new ?? $0.old }.max(), size: size)
            var index = 0
            eachLine(of: text) { range in
                let line = lines[index]
                index += 1
                let ground: OrbitPlatformColor? =
                    switch line.kind {
                    case .added: addedGround
                    case .removed: removedGround
                    case .gap: gapGround
                    case .same: nil
                    }
                if line.kind == .gap {
                    text.addAttribute(.foregroundColor, value: OrbitPlatformColor.orbitTertiary, range: range)
                }
                numbers.apply(to: text, range, (line.new ?? line.old).map(String.init), ground: ground)
            }
            return [text]
        }
    }

    /// What a command printed, with the colors it asked for and none of what only moves a terminal's cursor.
    static func output(_ output: String, size: CGFloat) -> [NSAttributedString] {
        let end = output.lastIndex { !$0.isWhitespace }.map(output.index(after:)) ?? output.startIndex
        var parts: [NSAttributedString] = []
        var rest = output[..<end]
        while !rest.isEmpty {
            let limit =
                rest.utf8.index(rest.startIndex, offsetBy: partLength, limitedBy: rest.endIndex) ?? rest.endIndex
            let line = rest.utf8[limit...].firstIndex(of: UInt8(ascii: "\n"))
            let end = line.map { rest.utf8.index(after: $0) } ?? rest.endIndex
            let part = String(rest[..<end])
            parts += cached("o\(size)|", part) { [terminalText(part, size: size)] }
            rest = rest[end...]
        }
        return parts
    }

    static func font(_ size: CGFloat) -> OrbitPlatformFont { .monospacedSystemFont(ofSize: size, weight: .regular) }

    private static func cached(_ look: String, _ text: String, _ make: () -> [NSAttributedString])
        -> [NSAttributedString]
    {
        let key = (look + text) as NSString
        if let hit = cache.object(forKey: key) { return hit.parts }
        let parts = make()
        cache.setObject(Parts(parts), forKey: key, cost: key.length * 2 + estimatedCost(of: parts))
        return parts
    }

    private static func estimatedCost(of parts: [NSAttributedString]) -> Int {
        var total = 0
        for part in parts {
            let length = part.length
            var runs = 0
            part.enumerateAttributes(
                in: NSRange(location: 0, length: length), options: .longestEffectiveRangeNotRequired
            ) { _, _, _ in
                runs += 1
            }
            total += length * 2 + runs * 128 + 256
        }
        return max(1, total)
    }

    private static func style(size: CGFloat) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        // One height for every line, whatever fonts its letters come from.
        let height = (size * 1.5).rounded()
        style.minimumLineHeight = height
        style.maximumLineHeight = height
        style.lineBreakMode = .byCharWrapping
        style.defaultTabInterval = size * 2.4
        style.tabStops = []
        return style
    }

    private static func attributes(size: CGFloat, color: OrbitPlatformColor = .orbitPrimary) -> [NSAttributedString.Key:
        Any]
    {
        let font = font(size)
        let slack = (size * 1.5).rounded() - (font.ascender - font.descender)
        return [
            .font: font, .foregroundColor: color, .paragraphStyle: style(size: size), .baselineOffset: slack / 2,
        ]
    }

    private static func plain(_ text: String, size: CGFloat) -> NSMutableAttributedString {
        NSMutableAttributedString(string: text, attributes: attributes(size: size))
    }

    private static func color(_ text: NSMutableAttributedString, _ spans: [OrbitCodeLanguage.Span]) {
        text.beginEditing()
        for span in spans where NSMaxRange(span.range) <= text.length {
            guard let color = colors[span.token] else { continue }
            text.addAttribute(.foregroundColor, value: color, range: span.range)
        }
        text.endEditing()
    }

    /// Hands on the range of each line with its line break, so an empty line has one too.
    private static func eachLine(of text: NSMutableAttributedString, _ use: (NSRange) -> Void) {
        let string = text.string as NSString
        var start = 0
        repeat {
            let line = string.lineRange(for: NSRange(location: start, length: 0))
            guard line.length > 0 else { break }
            use(line)
            start = NSMaxRange(line)
        } while start < string.length
    }

    /// The space line numbers take, when there are any, and how each line leaves it free.
    @MainActor
    private struct Numbers {
        let end: CGFloat
        let style: NSParagraphStyle

        init(last: Int?, size: CGFloat) {
            let digit = size * 0.62
            end = OrbitCodeText.margin + (last.map { CGFloat(max(2, "\($0)".count)) * digit } ?? 0)
            let style = OrbitCodeText.style(size: size)
            style.firstLineHeadIndent = end + (last == nil ? 0 : digit * 1.6)
            style.headIndent = style.firstLineHeadIndent
            style.tailIndent = -OrbitCodeText.margin
            self.style = style
        }

        func apply(
            to text: NSMutableAttributedString, _ range: NSRange, _ number: String?, ground: OrbitPlatformColor? = nil
        ) {
            let mark = OrbitAskLineMark(ground: ground, number: number, numberEnd: end)
            text.addAttributes([.paragraphStyle: style, .orbitLine: mark], range: range)
        }
    }

    // MARK: - Actions - Terminal

    private static func terminalText(_ raw: String, size: CGFloat) -> NSAttributedString {
        let base = attributes(size: size, color: .orbitSecondary)
        guard raw.contains("\u{1B}") || raw.contains("\r") || raw.contains("\u{8}") else {
            return NSAttributedString(string: raw, attributes: base)
        }
        let text = NSMutableAttributedString()
        var look = base
        for line in rewound(raw).split(separator: "\u{1B}", omittingEmptySubsequences: false).enumerated() {
            guard line.offset > 0 else {
                text.append(NSAttributedString(string: String(line.element), attributes: look))
                continue
            }
            // What follows an escape: `[…m` sets the color, and anything else moves the cursor or names the window.
            let body = line.element
            if let sequence = body.prefixMatch(of: /\[([0-9;:?]*)([@-~])/) {
                if sequence.2 == "m" { restyle(&look, String(sequence.1), base: base, size: size) }
                text.append(NSAttributedString(string: String(body[sequence.range.upperBound...]), attributes: look))
            } else if let title = body.prefixMatch(of: /\][^\u{7}]*(?:\u{7}|$)/) {
                text.append(NSAttributedString(string: String(body[title.range.upperBound...]), attributes: look))
            } else {
                text.append(NSAttributedString(string: String(body.dropFirst()), attributes: look))
            }
        }
        return text
    }

    /// Each line as it stood last, for a progress bar that went back over itself.
    private static func rewound(_ text: String) -> String {
        guard text.contains("\r") else { return text }
        return text.replacing("\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map { line in
            line.split(separator: "\r").last.map(String.init) ?? ""
        }.joined(separator: "\n")
    }

    private static func restyle(
        _ look: inout [NSAttributedString.Key: Any], _ codes: String, base: [NSAttributedString.Key: Any], size: CGFloat
    ) {
        let codes = codes.split(whereSeparator: { $0 == ";" || $0 == ":" }).compactMap { Int($0) }
        var index = 0
        if codes.isEmpty { look = base }
        while index < codes.count {
            switch codes[index] {
            case 0: look = base
            case 1: look[.font] = OrbitPlatformFont.monospacedSystemFont(ofSize: size, weight: .semibold)
            case 22: look[.font] = font(size)
            case 4: look[.underlineStyle] = NSUnderlineStyle.single.rawValue
            case 24: look[.underlineStyle] = nil
            case 30...37: look[.foregroundColor] = terminal[codes[index] - 30]
            case 90...97: look[.foregroundColor] = terminal[codes[index] - 90]
            case 39: look[.foregroundColor] = base[.foregroundColor]
            case 38, 48:
                // A color by its number, or by its parts, which only the letters take.
                let isPalette = index + 2 < codes.count && codes[index + 1] == 5
                if isPalette, codes[index] == 38 { look[.foregroundColor] = palette(codes[index + 2]) }
                if !isPalette, index + 4 < codes.count, codes[index] == 38 {
                    let parts = codes[(index + 2)...(index + 4)].reduce(0) { $0 << 8 | min(255, max(0, $1)) }
                    look[.foregroundColor] = OrbitPlatformColor.orbit(light: parts, dark: parts)
                }
                index += isPalette ? 2 : 4
            default: break
            }
            index += 1
        }
    }

    private static func palette(_ number: Int) -> OrbitPlatformColor {
        if number < 16 { return terminal[max(0, number) % 8] }
        if number >= 232 { return .orbitSecondary }
        let steps = [0, 95, 135, 175, 215, 255]
        let cube = min(number, 231) - 16
        let color = steps[cube / 36] << 16 | steps[cube / 6 % 6] << 8 | steps[cube % 6]
        return .orbit(light: color, dark: color)
    }
}
