import OhmCore
import SwiftUI

/// The measures of a reply's text, all from its size, as T3 Code sets them.
struct OrbitAskTextMetrics: Hashable {
    // MARK: - Static Variables

    /// The height of a line of text, and of a heading, in parts of its size.
    private static let line: CGFloat = 1.625
    private static let headingLine: CGFloat = 1.3
    /// What the system font takes for a line by itself.
    private static let naturalLine: CGFloat = 1.19

    // MARK: - Variables

    let size: CGFloat

    var font: Font { .system(size: size) }
    var mathSize: CGFloat { size + 0.5 }
    var codeSize: CGFloat { (size * 0.86).rounded() }
    var lineSpacing: CGFloat { size * (Self.line - Self.naturalLine) }
    /// Between two paragraphs, and between a paragraph and what isn't text.
    var paragraphSpacing: CGFloat { size * 0.74 }
    var blockSpacing: CGFloat { paragraphSpacing + lineSpacing }
    var itemSpacing: CGFloat { size * 0.28 }
    /// What a heading keeps above it besides.
    var headingSpacing: CGFloat { size * 0.6 }
    var indent: CGFloat { size * 1.43 }

    // MARK: - Actions

    func headingSize(_ level: Int) -> CGFloat {
        let scale: CGFloat =
            switch level {
            case ...1: 1.43
            case 2: 1.29
            case 3: 1.14
            default: 1
            }
        return (size * scale).rounded()
    }

    func headingLineSpacing(_ level: Int) -> CGFloat { headingSize(level) * (Self.headingLine - Self.naturalLine) }
}

/// Sets the paragraphs, headings, lists and quotes that follow one another in a reply as one text, so a selection runs
/// across them. What isn't text stands between two such runs.
@MainActor
struct OrbitAskProse {
    // MARK: - Static Variables

    private static let bullets = ["•", "◦", "▪"]
    private static let chip = OrbitPlatformColor.orbit(light: 0, dark: 0xFFFFFF, alpha: 0.08)
    private static let cache: NSCache<Key, NSAttributedString> = {
        let cache = NSCache<Key, NSAttributedString>()
        // Estimated bytes, plus a hard entry cap for many tiny table cells.
        cache.totalCostLimit = 2_000_000
        #if os(macOS)
            cache.countLimit = 4_000
        #else
            cache.countLimit = 2_000
        #endif
        return cache
    }()

    // MARK: - Types

    enum Section: Equatable {
        case text([NSAttributedString])
        case block(BrowserAskMathParser.Block)
        /// A link to a file on a paired Mac that is all its paragraph says.
        case file(title: String, link: ChatFileLink)
    }

    /// What a quote that starts with `[!NOTE]` and the like is.
    private struct Notice {
        let title: String
        let color: OrbitPlatformColor

        init?(_ line: String) {
            guard let kind = line.wholeMatch(of: /\[!(\w+)\]\s*/)?.1.uppercased() else { return nil }
            switch kind {
            case "NOTE": (title, color) = (String(localized: "Note"), .systemBlue)
            case "TIP": (title, color) = (String(localized: "Tip"), .systemGreen)
            case "IMPORTANT": (title, color) = (String(localized: "Important"), .systemPurple)
            case "WARNING": (title, color) = (String(localized: "Warning"), .systemOrange)
            case "CAUTION": (title, color) = (String(localized: "Caution"), .systemRed)
            default: return nil
            }
        }
    }

    /// All that says how a block is set. It names the turn, since a key that held one would keep every state of a reply
    /// that streamed.
    fileprivate struct Look: Hashable {
        let metrics: OrbitAskTextMetrics
        let colorScheme: ColorScheme
        let isMuted: Bool
        let isFirst: Bool
        let turnID: UUID?
        let page: BrowserAskReadPage?
        let spaceID: UUID?
        let workspacePath: String?
        let isRemote: Bool
        let repository: ChatRepository?
        let iconRevision: Int
    }

    /// One view's finished prose. The key holds no streaming turn or reply.
    final class Prefix {
        fileprivate var look: Look?
        fileprivate var filesApart = false
        fileprivate var blocks: [BrowserAskMathParser.Block] = []
        fileprivate var sections: [Section] = []
    }

    private enum Item: Hashable {
        case block(BrowserAskMathParser.Block)
        case plain(String)
        case cell(String, isHeader: Bool, alignment: Int)
    }

    private final class Key: NSObject {
        let item: Item
        let look: Look
        private let cachedHash: Int

        init(_ item: Item, _ look: Look) {
            self.item = item
            self.look = look
            var hasher = Hasher()
            hasher.combine(item)
            hasher.combine(look)
            cachedHash = hasher.finalize()
        }

        override var hash: Int { cachedHash }
        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? Key else { return false }
            return cachedHash == other.cachedHash && look == other.look && item == other.item
        }
    }

    // MARK: - Variables

    let metrics: OrbitAskTextMetrics
    let colorScheme: ColorScheme
    var isMuted = false
    /// How the links in it show.
    var links: OrbitAskLinks?

    private var color: OrbitPlatformColor { isMuted ? .orbitSecondary : .orbitPrimary }

    // MARK: - Actions

    /// Drops cached attributed prose runs under memory pressure.
    static func relieveMemoryPressure() {
        cache.removeAllObjects()
    }

    private static func estimatedCost(of text: NSAttributedString) -> Int {
        let length = text.length
        var runs = 0
        var attachments = 0
        text.enumerateAttributes(
            in: NSRange(location: 0, length: length), options: .longestEffectiveRangeNotRequired
        ) { attributes, _, _ in
            runs += 1
            if attributes[.attachment] != nil { attachments += 1 }
        }
        return max(1, length * 2 + runs * 128 + attachments * 16_384 + 256)
    }

    /// The texts Find in Chat looks through in `section`, in the order they are marked.
    func findable(in section: Section) -> [String] {
        switch section {
        case .text(let parts): [parts.map(\.string).joined()]
        case .block(.code(_, let code)): [code]
        case .block(.table(let headers, _, let rows)):
            (headers + rows.flatMap(\.self)).map { cell($0, isHeader: false, alignment: .natural).string }
        case .block, .file: []
        }
    }

    /// Prefix-sum of Find in Chat matches before each piece, including the frozen part of its text.
    func pieceOffsets(for reply: OrbitAskMarkdown.Rendered, words: String, filesApart: Bool) -> [Int] {
        var total = 0
        return reply.pieces.map { piece in
            let offset = total
            for text in findable(in: piece, filesApart: filesApart) {
                total += OrbitAskTextView.places(of: words, in: text).count
            }
            return offset
        }
    }

    func findable(in piece: OrbitAskMarkdown.Piece, filesApart: Bool) -> [String] {
        guard case .blocks(let blocks) = piece else { return [] }
        return sections(of: blocks, filesApart: filesApart).flatMap(findable)
    }

    func sections(
        of blocks: [BrowserAskMathParser.Block], filesApart: Bool = false,
        preceding: [BrowserAskMathParser.Block] = [], cache: Prefix? = nil
    ) -> [Section] {
        var sections: [Section] = []
        var pending: [NSAttributedString] = []
        if let cache, !preceding.isEmpty {
            let key = look(isFirst: true)
            if cache.look != key || cache.filesApart != filesApart || cache.blocks != preceding {
                cache.look = key
                cache.filesApart = filesApart
                cache.blocks = preceding
                cache.sections = self.sections(of: preceding, filesApart: filesApart)
            }
            sections = cache.sections
            // Continue the same native text, including its inter-paragraph newline.
            if case .text(let parts) = sections.last {
                pending = parts
                sections.removeLast()
            }
        }
        func flush() {
            if !pending.isEmpty {
                sections.append(.text(pending))
                pending.removeAll(keepingCapacity: true)
            }
        }
        for block in blocks {
            if filesApart, case .paragraph(let body) = block, let file = OrbitAskMarkdown.standaloneFileLink(in: body) {
                flush()
                sections.append(.file(title: file.title, link: file.link))
                continue
            }
            guard block.isText else {
                flush()
                if case .pictures(let pictures) = block {
                    let resolved = pictures.map(resolvePicture)
                    if case .block(.pictures(let existing))? = sections.last {
                        sections[sections.count - 1] = .block(.pictures(existing + resolved))
                    } else {
                        sections.append(.block(.pictures(resolved)))
                    }
                } else {
                    sections.append(.block(block))
                }
                continue
            }
            pending.append(text(of: block, isFirst: pending.isEmpty))
        }
        flush()
        return sections
    }

    // MARK: - Actions - Reply pictures

    /// Reserve visible embeds before promoting links, including links earlier in a streaming reply.
    func reply(_ text: String, about page: BrowserAskReadPage? = nil, cachesPrefix: Bool = false)
        -> OrbitAskMarkdown.Rendered
    {
        let reply = OrbitAskMarkdown.rendered(of: text, about: page, cachesPrefix: cachesPrefix)
        guard text.utf8.contains(0x5B) else { return reply }
        let workspace = links?.workspacePath
        var shown = Set(reply.visibleEmbeddedSources.map { OrbitAskMarkdown.pictureIdentity(of: $0, in: workspace) })
        return reply.replacingBlocks { blocks in
            var result: [BrowserAskMathParser.Block] = []
            var start = blocks.startIndex
            for (index, block) in blocks.enumerated() {
                guard case .paragraph(let body) = block, body.utf8.contains(0x5B),
                    let linked = Self.linkedPictures(in: body)
                else { continue }
                let pictures = linked.pictures.filter {
                    shown.insert(OrbitAskMarkdown.pictureIdentity(path: $0.source, in: workspace)).inserted
                }
                guard linked.isStandalone || !pictures.isEmpty else { continue }
                result.append(contentsOf: blocks[start..<index])
                if !linked.isStandalone { result.append(block) }
                if !pictures.isEmpty { result.append(.pictures(pictures)) }
                start = index + 1
            }
            guard start > 0 else { return nil }
            result.append(contentsOf: blocks[start...])
            return result
        }
    }

    /// A relative embed can replace an absolute download link. It needs the same local file to load.
    private func resolvePicture(_ picture: BrowserAskMathParser.Picture) -> BrowserAskMathParser.Picture {
        guard let links, !links.isRemote, let workspace = links.workspacePath,
            !picture.source.hasPrefix("/"), let file = ChatFileLink(target: picture.source),
            !file.path.hasPrefix("/"), let path = ChatFileLink.resolve(file.path, in: workspace)
        else { return picture }
        return .init(name: picture.name, source: path, page: picture.page)
    }

    /// Extracts local or relative raster image links (`[label](path.png)`) from a Markdown paragraph.
    private static func linkedPictures(in body: String)
        -> (isStandalone: Bool, pictures: [BrowserAskMathParser.Picture])?
    {
        guard body.contains("](") else { return nil }
        var pictures: [BrowserAskMathParser.Picture] = []
        var hasOtherText = false
        func append(_ file: ChatFileLink, name: String) {
            pictures.append(.init(name: name.isEmpty ? file.filename : name, source: file.path))
        }
        for inlineRun in BrowserAskRichParagraph.inlineRuns(in: body) {
            switch inlineRun {
            case .attributed(let attributed):
                for run in attributed.runs {
                    let chunk = String(attributed[run.range].characters)
                    if let url = run.link, let file = ChatFileLink(url: url), file.isImage {
                        append(file, name: chunk)
                    } else if chunk.contains(where: { !$0.isWhitespace && !$0.isPunctuation }) {
                        hasOtherText = true
                    }
                }
            case .math(_, let raw, let link):
                if let url = link, let file = ChatFileLink(url: url), file.isImage {
                    append(file, name: raw)
                } else {
                    hasOtherText = true
                }
            }
        }
        return pictures.isEmpty ? nil : (!hasOtherText, pictures)
    }

    // MARK: - Actions - Text

    /// `words` as they were typed, without Markdown.
    func plain(_ words: String) -> NSAttributedString {
        let key = Key(.plain(words), look(isFirst: true, usesLinks: false))
        if let hit = Self.cache.object(forKey: key) { return hit }
        let text = NSMutableAttributedString(attributedString: string(words, font(metrics.size)))
        text.addAttribute(
            .paragraphStyle, value: paragraph(isFirst: true), range: NSRange(location: 0, length: text.length))
        Self.cache.setObject(text, forKey: key, cost: Self.estimatedCost(of: text))
        return text
    }

    /// One cell of a table.
    func cell(_ words: String, isHeader: Bool, alignment: NSTextAlignment) -> NSAttributedString {
        let key = Key(.cell(words, isHeader: isHeader, alignment: alignment.rawValue), look(isFirst: true))
        if let hit = Self.cache.object(forKey: key) { return hit }
        let text = NSMutableAttributedString(
            attributedString: inline(words, size: metrics.size, weight: isHeader ? .semibold : .regular))
        let style = paragraph(isFirst: true)
        style.alignment = alignment
        text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
        Self.cache.setObject(text, forKey: key, cost: Self.estimatedCost(of: text))
        return text
    }

    private func look(isFirst: Bool, usesLinks: Bool = true) -> Look {
        Look(
            metrics: metrics, colorScheme: colorScheme, isMuted: isMuted, isFirst: isFirst,
            turnID: usesLinks ? links?.turn.id : nil,
            page: usesLinks ? links?.turn.citedPage : nil,
            spaceID: usesLinks ? links?.spaceID : nil,
            workspacePath: usesLinks ? links?.workspacePath : nil,
            isRemote: usesLinks ? (links?.isRemote ?? false) : false,
            repository: usesLinks ? links?.repository : nil,
            iconRevision: usesLinks ? (links?.sites.iconRevision ?? 0) : 0)
    }

    private func text(of block: BrowserAskMathParser.Block, isFirst: Bool) -> NSAttributedString {
        let key = Key(.block(block), look(isFirst: isFirst))
        if let hit = Self.cache.object(forKey: key) { return hit }
        let text = NSMutableAttributedString()
        switch block {
        case .paragraph(let body):
            let lines = body.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            let style = paragraph(isFirst: isFirst)
            if BrowserAskMathParser.isQuoteLine(lines.first ?? "") {
                var words = lines.map { $0.hasPrefix("> ") ? String($0.dropFirst(2)) : $0 == ">" ? "" : $0 }
                let notice = Notice(words[0])
                if let notice {
                    words.removeFirst()
                    text.append(
                        string(notice.title + "\u{2028}", font(metrics.size, weight: .semibold), color: notice.color))
                }
                text.append(inline(words.joined(separator: "\n"), size: metrics.size))
                style.firstLineHeadIndent = metrics.size
                style.headIndent = metrics.size
                let bar = OrbitAskLineMark(bar: notice?.color ?? .orbitTertiary)
                text.addAttribute(.orbitLine, value: bar, range: NSRange(location: 0, length: text.length))
            } else {
                text.append(inline(body, size: metrics.size))
            }
            text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
        case .heading(let level, let title):
            let style = paragraph(isFirst: isFirst)
            style.lineSpacing = metrics.headingLineSpacing(level)
            if !isFirst { style.paragraphSpacingBefore += metrics.headingSpacing }
            text.append(inline(title, size: metrics.headingSize(level), weight: .semibold))
            text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
        case .list(let items): append(items, to: text, isFirst: isFirst)
        default: break
        }
        if !isFirst { text.insert(NSAttributedString(string: "\n"), at: 0) }
        Self.cache.setObject(text, forKey: key, cost: Self.estimatedCost(of: text))
        return text
    }

    private func paragraph(isFirst: Bool) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = metrics.lineSpacing
        style.paragraphSpacingBefore = isFirst ? 0 : metrics.paragraphSpacing
        return style
    }

    /// Markers hang in front of their items, so wrapped lines stay with the text.
    private func append(_ items: [BrowserAskMathParser.ListItem], to text: NSMutableAttributedString, isFirst: Bool) {
        let digits = items.map { if case .number(let number) = $0.marker { number.count } else { 0 } }.max() ?? 0
        // Room for the longest number, so a list's items line up.
        let gap = metrics.size * 0.4
        let marker = max(metrics.indent - gap, CGFloat(digits) * metrics.size * 0.6)
        for (index, item) in items.enumerated() {
            let start = CGFloat(item.depth) * (marker + gap)
            let style = paragraph(isFirst: isFirst && index == 0)
            if index > 0 { style.paragraphSpacingBefore = metrics.itemSpacing + (item.isLoose ? gap : 0) }
            style.tabStops = [
                NSTextTab(textAlignment: .right, location: start + marker),
                NSTextTab(textAlignment: .left, location: start + marker + gap),
            ]
            style.headIndent = start + marker + gap
            let line = NSMutableAttributedString()
            if index > 0 { line.append(NSAttributedString(string: "\n")) }
            let head = NSMutableAttributedString(string: "\t", attributes: [.font: font(metrics.size)])
            head.append(sign(of: item))
            head.append(NSAttributedString(string: "\t", attributes: [.font: font(metrics.size)]))
            let source = String(repeating: "  ", count: item.depth) + item.marker.source + " "
            head.addAttribute(.orbitSource, value: source, range: NSRange(location: 0, length: head.length))
            line.append(head)
            line.append(inline(item.text, size: metrics.size))
            line.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
            text.append(line)
        }
    }

    private func sign(of item: BrowserAskMathParser.ListItem) -> NSAttributedString {
        switch item.marker {
        case .bullet: string(Self.bullets[min(item.depth, 2)], font(metrics.size))
        case .number(let number):
            string(number, .monospacedDigitSystemFont(ofSize: metrics.size, weight: .regular))
        case .task(let isDone):
            string(isDone ? "☑" : "☐", font(metrics.size), color: isDone ? .orbitAccent : .orbitSecondary)
        }
    }

    private func font(_ size: CGFloat, weight: OrbitPlatformFont.Weight = .regular) -> OrbitPlatformFont {
        .systemFont(ofSize: size, weight: weight)
    }

    private func string(_ text: String, _ font: OrbitPlatformFont, color: OrbitPlatformColor? = nil)
        -> NSAttributedString
    {
        NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color ?? self.color])
    }

    /// A paragraph's words with their emphasis, code, links and equations.
    private func inline(_ words: String, size: CGFloat, weight: OrbitPlatformFont.Weight = .regular)
        -> NSAttributedString
    {
        let text = NSMutableAttributedString()
        // A site named twice in a sentence or an item shows its icon once.
        var sites: Set<String> = []
        let repository = links?.repository
        var masked = repository == nil ? nil : Self.maskedEscapes(in: words)?.makeIterator()
        for run in BrowserAskRichParagraph.inlineRuns(in: words) {
            switch run {
            case .attributed(let words):
                var last: URL?
                for run in words.runs {
                    defer { last = run.link }
                    // A break inside a paragraph keeps to it, and an item's lines to their item.
                    let piece = String(words[run.range].characters).replacing("\n", with: "\u{2028}")
                    let mask = masked?.next()
                    let intent = run.inlinePresentationIntent ?? []
                    let isCode = intent.contains(.code)
                    var font =
                        isCode
                        ? OrbitPlatformFont.monospacedSystemFont(ofSize: size * 0.88, weight: weight)
                        : self.font(size, weight: intent.contains(.stronglyEmphasized) ? .semibold : weight)
                    if intent.contains(.emphasized) { font = font.orbitItalic }
                    var look: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
                    if isCode { look[.orbitChip] = Self.chip }
                    if intent.contains(.strikethrough) { look[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                    guard let link = run.link else {
                        let start = text.length
                        text.append(NSAttributedString(string: piece, attributes: look))
                        if !isCode, let repository {
                            for match in repository.matches(in: piece) {
                                var range = NSRange(match.range, in: piece)
                                if let mask {
                                    guard let span = Range(range, in: mask), mask[span] == piece[match.range] else {
                                        continue
                                    }
                                }
                                range.location += start
                                text.addAttributes(
                                    [.link: match.url, .foregroundColor: OrbitPlatformColor.orbitAccent], range: range)
                            }
                        }
                        continue
                    }
                    if let fileLink = ChatFileLink(url: link) {
                        let isRemote = links?.isRemote ?? false
                        let workspace = isRemote ? nil : links?.workspacePath
                        let resolved =
                            workspace.flatMap { ChatFileLink.resolve(fileLink.path, in: $0) }
                            ?? (fileLink.path.hasPrefix("/") ? fileLink.path : nil)
                            ?? (fileLink.path.hasPrefix("~/")
                                ? (fileLink.path as NSString).expandingTildeInPath : nil)
                        let displayName = fileLink.displayTitle(for: piece)
                        let mark = OrbitAskFileMark(
                            link: fileLink, resolvedPath: resolved, isRemote: isRemote, displayName: displayName)
                        let nameColor: OrbitPlatformColor =
                            fileLink.opensInBrowserTab ? .orbitAccent : color
                        var fileLook: [NSAttributedString.Key: Any] = [
                            .font: self.font(size, weight: .medium),
                            .foregroundColor: nameColor,
                            .link: link,
                            .orbitFile: mark,
                        ]
                        #if os(macOS)
                            fileLook[.toolTip] = mark.tooltip
                        #endif
                        if intent.contains(.strikethrough) {
                            fileLook[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                        }
                        if link != last {
                            text.append(OrbitAskFileMark.iconText(mark, size: size, like: fileLook))
                        }
                        text.append(NSAttributedString(string: displayName, attributes: fileLook))
                        if let suffix = fileLink.lineSuffix, !displayName.hasSuffix(suffix) {
                            var suffixLook = fileLook
                            suffixLook[.font] = self.font(size, weight: .regular)
                            suffixLook[.foregroundColor] = OrbitPlatformColor.orbitSecondary
                            text.append(NSAttributedString(string: suffix, attributes: suffixLook))
                        }
                        continue
                    }
                    look[.link] = link
                    look[.foregroundColor] = OrbitPlatformColor.orbitAccent
                    if link != last, !isCode, !isMuted, let site = links?.site(of: link), sites.insert(site).inserted {
                        text.append(OrbitAskSiteMark.text(site, size: size, like: look))
                    }
                    let isBare = !isCode && [piece, "http://" + piece].contains(link.absoluteString)
                    if isBare, let links {
                        look[.orbitSource] = piece
                        text.append(NSAttributedString(string: links.name(of: link), attributes: look))
                    } else {
                        text.append(NSAttributedString(string: piece, attributes: look))
                    }
                }
            case .math(let latex, let raw, let link):
                text.append(equation(latex, raw: raw, link: link, size: size))
            }
        }
        return text
    }

    /// Markdown consumes the escape in `\#1`. Parse a same-width stand-in only for matching,
    /// leaving the displayed characters, code and explicit link destinations entirely alone.
    private static func maskedEscapes(in words: String) -> [String]? {
        guard words.contains("\\#") || words.contains("\\!") else { return nil }
        let masked = words.replacing("\\#", with: "\\%").replacing("\\!", with: "\\%")
        return BrowserAskRichParagraph.inlineRuns(in: masked).flatMap { inline -> [String] in
            guard case .attributed(let text) = inline else { return [] }
            return text.runs.map { String(text[$0.range].characters) }
        }
    }

    private func equation(_ latex: String, raw: String, link: URL?, size: CGFloat) -> NSAttributedString {
        let formula = BrowserAskFormulaAttachment.named(
            latex, fontSize: size + 0.5, color: isMuted ? .secondary : .primary, colorScheme: colorScheme)
        guard link == nil, let formula
        else {
            let text = NSMutableAttributedString(attributedString: string(link == nil ? raw : latex, font(size)))
            if let link { text.addAttribute(.link, value: link, range: NSRange(location: 0, length: text.length)) }
            return text
        }
        let text = NSMutableAttributedString(attachment: formula)
        text.addAttributes([.orbitSource: raw, .font: font(size)], range: NSRange(location: 0, length: text.length))
        return text
    }
}

extension BrowserAskMathParser.Block {
    /// Whether it is set with the text around it.
    var isText: Bool {
        switch self {
        case .paragraph, .heading, .list: true
        case .code, .displayMath, .table, .divider, .pictures, .details: false
        }
    }
}

extension BrowserAskMathParser.ListItem.Marker {
    fileprivate var source: String {
        switch self {
        case .bullet: "-"
        case .number(let number): number
        case .task(let isDone): isDone ? "- [x]" : "- [ ]"
        }
    }
}

extension OrbitPlatformFont {
    fileprivate var orbitItalic: OrbitPlatformFont {
        #if os(macOS)
            NSFont(
                descriptor: fontDescriptor.withSymbolicTraits(fontDescriptor.symbolicTraits.union(.italic)),
                size: pointSize)
                ?? self
        #else
            fontDescriptor.withSymbolicTraits(fontDescriptor.symbolicTraits.union(.traitItalic))
                .map { UIFont(descriptor: $0, size: pointSize) } ?? self
        #endif
    }
}
