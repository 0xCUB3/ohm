import Foundation
import SwiftUI
@_spi(Textual) import SwiftUIMath

/// A Markdown or text file as the page Ohm draws for it, from the same blocks and words as a reply in Ask. Nothing in the
/// file is taken for HTML, so it can run nothing.
@MainActor
struct BrowserNoteHTML {
    // MARK: - Static Variables

    private static let linkSchemes: Set<String> = ["http", "https", "mailto", "tel", "file"]
    private static let mathSize: CGFloat = 18

    // MARK: - Variables

    let html: String
    let title: String

    /// The folder relative links start from.
    private let folder: URL

    // MARK: - Initializers

    init(_ text: String, of file: URL) {
        folder = file.deletingLastPathComponent()
        let name = file.deletingPathExtension().lastPathComponent
        guard file.pathExtension.lowercased().hasPrefix("m") else {
            (html, title) = ("<pre class=\"plain\">\(Self.linked(text))</pre>", file.lastPathComponent)
            return
        }
        var (page, heading): (String, String?) = ("", nil)
        var text = text.replacing(/(?s)<!--.*?-->/, with: "")
        if let facts = text.prefixMatch(of: /---\n(?s:(.*?))\n---(?=\n|$)/) {
            page += "<pre class=\"facts\">\(Self.escaped(String(facts.1)))</pre>"
            text.removeSubrange(facts.range)
        }
        let writer = Writer(folder: folder)
        for block in BrowserAskMathParser.blocks(in: text) {
            if heading == nil, case .heading(_, let words) = block { heading = writer.plain(words) }
            page += writer.html(of: block)
        }
        (html, title) = (page, heading ?? name)
    }

    // MARK: - Types

    /// Writes the blocks of one file.
    @MainActor
    private final class Writer {
        let folder: URL
        private var places: [String: Int] = [:]

        init(folder: URL) { self.folder = folder }

        func html(of block: BrowserAskMathParser.Block) -> String {
            switch block {
            case .heading(let level, let text):
                return "<h\(level) id=\"\(place(of: text))\">\(inline(text))</h\(level)>"
            case .divider: return "<hr>"
            case .pictures(let pictures):
                return pictures.map { picture in
                    guard let source = URL(string: picture.source).flatMap(address) else {
                        return "<p>\(escaped(picture.name))</p>"
                    }
                    return "<p><img src=\"\(escaped(source))\" alt=\"\(escaped(picture.name))\"></p>"
                }.joined()
            case .details(let summary, let body):
                return "<details><summary>\(inline(summary))</summary>"
                    + BrowserAskMathParser.blocks(in: body).map(html(of:)).joined() + "</details>"
            case .code(let language, let code):
                let label = language.map { " aria-label=\"\(escaped($0))\"" } ?? ""
                return "<pre\(label)><code>\(escaped(code))</code></pre>"
            case .displayMath(let latex): return displayMath(latex)
            case .list(let items): return list(items)
            case .table(let headers, let alignments, let rows):
                func cells(_ row: [String], _ tag: String) -> String {
                    row.enumerated().map { index, cell in
                        let side = alignments.indices.contains(index) ? alignments[index] : .leading
                        let style =
                            side == .leading ? "" : " style=\"text-align:\(side == .center ? "center" : "end")\""
                        return "<\(tag)\(style)>\(inline(cell))</\(tag)>"
                    }.joined()
                }
                return "<div class=\"table\"><table><thead><tr>\(cells(headers, "th"))</tr></thead><tbody>"
                    + rows.map { "<tr>\(cells($0, "td"))</tr>" }.joined() + "</tbody></table></div>"
            case .paragraph(let text):
                let lines = text.components(separatedBy: "\n")
                guard BrowserAskMathParser.isQuoteLine(lines[0]) else { return "<p>\(inline(text))</p>" }
                let quoted = lines.map { $0.drop { $0 == ">" }.trimmingCharacters(in: .whitespaces) }
                return "<blockquote>"
                    + BrowserAskMathParser.blocks(in: quoted.joined(separator: "\n")).map(html(of:)).joined()
                    + "</blockquote>"
            }
        }

        private func list(_ items: [BrowserAskMathParser.ListItem]) -> String {
            var (page, open): (String, [String]) = ("", [])
            for item in items {
                var tag = "ul"
                var start = ""
                if case .number(let number) = item.marker {
                    tag = "ol"
                    start = " start=\"\(number.prefix { $0.isNumber })\""
                }
                while open.count > item.depth + 1 { page += "</li></\(open.removeLast())>" }
                if open.count == item.depth + 1 {
                    page += "</li>"
                    if open.last != tag {
                        page += "</\(open.removeLast())>"
                    }
                }
                if open.count <= item.depth {
                    page += "<\(tag)\(start)>"
                    open.append(tag)
                }
                let words = item.text.components(separatedBy: "\n\n").map(inline).joined(separator: "<p>")
                if case .task(let isDone) = item.marker {
                    page += "<li class=\"task\(isDone ? " done" : "")\"><input type=\"checkbox\" disabled"
                    page +=
                        " aria-label=\"\(escaped(String(plain(item.text).prefix(120))))\"\(isDone ? " checked" : "")>"
                    page += "<span class=\"words\">\(words)</span>"
                } else {
                    page += "<li\(item.isLoose ? " class=\"loose\"" : "")>\(words)"
                }
            }
            while let tag = open.popLast() { page += "</li></\(tag)>" }
            return page
        }

        /// What a link to a heading calls it, as GitHub does.
        private func place(of heading: String) -> String {
            let name = plain(heading).lowercased().replacing(" ", with: "-").filter {
                $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_"
            }
            defer { places[name, default: 0] += 1 }
            return escaped(places[name].map { "\(name)-\($0)" } ?? name)
        }

        func plain(_ text: String) -> String {
            BrowserAskRichParagraph.inlineRuns(in: text).map { run in
                switch run {
                case .attributed(let words): String(words.characters)
                case .math(_, let raw, _): raw
                }
            }.joined()
        }

        // MARK: - Actions - Words

        func inline(_ text: String) -> String {
            var (page, link): (String, String?) = ("", nil)
            func follow(_ next: String?) {
                guard next != link else { return }
                if link != nil { page += "</a>" }
                if let next { page += "<a href=\"\(escaped(next))\">" }
                link = next
            }
            for run in BrowserAskRichParagraph.inlineRuns(in: text) {
                switch run {
                case .math(let latex, let raw, let url):
                    follow(url.flatMap(address))
                    page += math(latex, raw: raw, style: .text)
                case .attributed(let words):
                    for part in words.runs {
                        let intent = part.inlinePresentationIntent ?? []
                        let words = String(words[part.range].characters)
                        if let image = part.imageURL {
                            follow(part.link.flatMap(address))
                            page += "<img src=\"\(escaped(address(image) ?? ""))\" alt=\"\(escaped(words))\">"
                            continue
                        }
                        // A path in code, which is how notes name their files, opens the file.
                        let isCode = intent.contains(.code)
                        follow(part.link.flatMap(address) ?? (isCode ? file(named: words) : nil))
                        if intent.contains(.inlineHTML) {
                            page += words.lowercased().hasPrefix("<br") ? "<br>" : escaped(words)
                            continue
                        }
                        let tags = [
                            (InlinePresentationIntent.stronglyEmphasized, "strong"), (.emphasized, "em"),
                            (.strikethrough, "s"), (.code, "code"),
                        ].filter { intent.contains($0.0) }.map(\.1)
                        page += tags.map { "<\($0)>" }.joined()
                        page += isCode || link != nil ? escaped(words) : BrowserNoteHTML.linked(words)
                        page += tags.reversed().map { "</\($0)>" }.joined()
                        if intent.contains(.lineBreak) { page += "<br>" }
                    }
                }
            }
            follow(nil)
            return page
        }

        private func address(_ url: URL) -> String? {
            if url.relativeString.hasPrefix("#") { return url.relativeString }
            guard let whole = URL(string: url.relativeString, relativeTo: folder)?.absoluteURL,
                BrowserNoteHTML.linkSchemes.contains(whole.scheme?.lowercased() ?? "")
            else { return nil }
            return whole.absoluteString
        }

        private func file(named name: String) -> String? {
            guard name.count < 300, name.contains(where: { $0 == "." || $0 == "/" }), !name.contains("\n"),
                !name.hasPrefix("/"), !name.hasPrefix("..")
            else { return nil }
            let file = folder.appending(path: name)
            return FileManager.default.fileExists(atPath: file.path) ? file.absoluteString : nil
        }

        private func escaped(_ text: String) -> String { BrowserNoteHTML.escaped(text) }

        // MARK: - Actions - Math

        private func displayMath(_ latex: String) -> String {
            let whole = BrowserAskDisplayMathBlock.extractDisplayDecorations(latex)
            let lines = BrowserAskDisplayMathBlock.renderableLines(
                from: whole.body, font: Math.Font(name: .latinModern, size: BrowserNoteHTML.mathSize), maxWidth: 650)
            guard !lines.isEmpty else { return "<pre><code>\(escaped(latex))</code></pre>" }
            return lines.map { "<div class=\"display\">\(math($0.expr, raw: $0.expr, style: .display))</div>" }.joined()
        }

        /// A formula as a shape in the color of the text around it, with what it was written as for whoever reads the
        /// page aloud, searches it or copies it.
        private func math(_ latex: String, raw: String, style: Math.TypesettingStyle) -> String {
            let formula =
                style == .display
                ? latex
                : BrowserAskDisplayMathBlock.prepareForSwiftUIMath(BrowserAskDisplayMathBlock.normalize(latex))
            let font = Math.Font(name: .latinModern, size: BrowserNoteHTML.mathSize)
            let bounds = Math.typographicBounds(for: formula, fitting: .unspecified, font: font, style: style)
            let renderer = ImageRenderer(
                content: Math(formula).mathTypesettingStyle(style).mathFont(font).foregroundStyle(.black))
            renderer.scale = 4
            guard bounds.width > 0.5, let image = renderer.cgImage,
                let png = NSMutableData() as CFMutableData?,
                let file = CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil)
            else { return "<code>\(escaped(raw))</code>" }
            CGImageDestinationAddImage(file, image, nil)
            guard CGImageDestinationFinalize(file) else { return "<code>\(escaped(raw))</code>" }
            let (width, height) = (Double(image.width) / 4, Double(image.height) / 4)
            return "<span class=\"math\" role=\"math\" aria-label=\"\(escaped(latex))\" style=\"width:\(width)px;"
                + "height:\(height)px;vertical-align:-\(style == .display ? 0 : Double(bounds.descent))px;"
                + "--glyphs:url(data:image/png;base64,\((png as Data).base64EncodedString()))\">"
                + "<span>\(escaped(raw))</span></span>"
        }
    }

    // MARK: - Actions - Text

    fileprivate static func escaped(_ text: String) -> String {
        text.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;")
            .replacing("\"", with: "&quot;")
    }

    /// `text` with the web addresses in it as links.
    fileprivate static func linked(_ text: String) -> String {
        var (page, next) = ("", text.startIndex)
        for match in text.matches(of: /https?:\/\/[^\s<>"]*[^\s<>".,;:!?)\]'*_]/) {
            let address = escaped(String(match.0))
            page += escaped(String(text[next..<match.range.lowerBound])) + "<a href=\"\(address)\">\(address)</a>"
            next = match.range.upperBound
        }
        return page + escaped(String(text[next...]))
    }
}
