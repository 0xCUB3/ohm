import OhmCore
import SwiftUI

/// The system's own text view with Ask's text in it, for reading, selecting and copying.
final class OrbitAskTextView: OrbitAskPlatformTextView {
    // MARK: - Variables

    var openURL: ((URL) -> Void)?
    var fileLinkActions: OrbitAskFileLinkActions?
    var links: OrbitAskLinks?
    /// The part of a turn it shows, which a selection runs over and a quote names.
    var source: OrbitAskSource?
    weak var quoting: OrbitAskQuoting? {
        didSet { quoting?.add(self) }
    }
    var actions: [OrbitAskTextAction] = []
    /// What new words come in at, or nil where they are simply there.
    weak var pace: OrbitAskPace?
    var onCut: ((OrbitAskText.Cut) -> Void)?
    var followsEnd = false
    /// How tall the text may get before it scrolls.
    var tallest = CGFloat.infinity {
        didSet { if tallest != oldValue { sizes.removeAll() } }
    }

    let shape: OrbitAskText.Shape
    let storage = NSTextStorage()
    let layout = OrbitAskTextLayout()
    let container: NSTextContainer
    private var parts: [NSAttributedString] = []
    private var sizes: [CGFloat: CGSize] = [:]
    private var found = OrbitAskFound()
    /// Whether the text is laid out for a width it isn't shown in, which the system's view answers by resizing itself.
    private var isMeasuring = false
    /// Whether the end is where the person left the text. A box that follows opens there.
    var isAtEnd = true
    var wasScrolled = false
    #if os(macOS)
        /// Where the press that selects began, in the window, while it goes on.
        var press: CGPoint?
    #endif

    // MARK: - Initializers

    init(shape: OrbitAskText.Shape) {
        self.shape = shape
        container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.allowsNonContiguousLayout = true
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        super.init(frame: .zero, textContainer: container)
        configure()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // MARK: - Actions - Text

    /// Shows `newer`, setting again only from the first line that isn't as it was.
    func show(_ newer: [NSAttributedString]) {
        let same = zip(parts, newer).prefix { $0 === $1 || $0.isEqual(to: $1) }.count
        guard same < max(parts.count, newer.count) else { return }
        let changed = NSMutableAttributedString()
        for part in newer[same...] { changed.append(part) }
        let lines = parts.indices.contains(same) ? Self.lines(startingBoth: parts[same], changed) : 0
        changed.deleteCharacters(in: NSRange(location: 0, length: lines))
        let start = parts[..<same].reduce(lines) { $0 + $1.length }
        let oldLength = storage.length - start
        let kept =
            pace == nil
            ? 0
            : Self.commonPrefixUTF16(storage.string as NSString, from: start, with: changed.string as NSString)
        storage.beginEditing()
        if kept == oldLength, oldLength > 0, changed.length > kept,
            storage.attributedSubstring(from: NSRange(location: start, length: oldLength))
                .isEqual(to: changed.attributedSubstring(from: NSRange(location: 0, length: kept)))
        {
            let tail = changed.attributedSubstring(from: NSRange(location: kept, length: changed.length - kept))
            storage.replaceCharacters(in: NSRange(location: storage.length, length: 0), with: tail)
        } else {
            storage.replaceCharacters(in: NSRange(location: start, length: oldLength), with: changed)
        }
        storage.endEditing()
        parts = newer
        sizes.removeAll()
        // What is marked stays while its words do.
        if let selected = layout.selected, NSMaxRange(selected) > start { layout.selected = nil }
        if let quoted = layout.quoted, NSMaxRange(quoted.range) > start { layout.quoted = nil }
        found = OrbitAskFound()
        (layout.found, layout.current) = ([], nil)
        if let pace {
            // Words set anew, as when a line becomes a heading, were there already.
            let first = kept == oldLength ? kept : max(kept, min(oldLength, changed.length))
            let added = NSRange(location: start + first, length: changed.length - first)
            if added.length > 0 {
                layout.comeIn(added)
                pace.fadeIn(self)
            }
        }
        textChanged()
    }

    /// How many letters the whole lines take that `older` and `newer` both start with, in the same look.
    private static func lines(startingBoth older: NSAttributedString, _ newer: NSAttributedString) -> Int {
        let oldString = older.string as NSString
        let common = commonPrefixUTF16(oldString, from: 0, with: newer.string as NSString)
        guard common > 0 else { return 0 }
        let end = NSMaxRange(
            oldString.range(of: "\n", options: .backwards, range: NSRange(location: 0, length: common)))
        guard end > 0, end <= common else { return 0 }
        let lines = NSRange(location: 0, length: end)
        return older.attributedSubstring(from: lines).isEqual(to: newer.attributedSubstring(from: lines)) ? end : 0
    }

    private static func commonPrefixUTF16(_ older: NSString, from start: Int, with newer: NSString) -> Int {
        let limit = min(older.length - start, newer.length)
        var offset = 0
        while offset < limit, older.character(at: start + offset) == newer.character(at: offset) {
            offset += 1
        }
        return offset
    }

    /// The size of the text in `width`, or of as much of it as a box shows.
    func size(in width: CGFloat) -> CGSize {
        if let known = sizes[width] { return known }
        isMeasuring = true
        let target = CGSize(width: shape.wraps ? min(width, 100_000) : 100_000, height: .greatestFiniteMagnitude)
        if container.size != target { container.size = target }
        var height: CGFloat
        if tallest.isFinite {
            layout.ensureLayout(forBoundingRect: CGRect(x: 0, y: 0, width: width, height: tallest + 1), in: container)
            let isWhole = layout.firstUnlaidCharacterIndex() >= storage.length
            height = isWhole ? min(layout.usedRect(for: container).maxY, tallest) : tallest
        } else {
            layout.ensureLayout(for: container)
            height = layout.usedRect(for: container).maxY
        }
        let size = CGSize(
            width: shape == .hug ? longestLine.rounded(.up) : width,
            height: height.rounded(.up))
        sizes[width] = size
        isMeasuring = false
        fitContainer()
        return size
    }

    /// How wide the longest line is as laid out. In a text view that lays out out of order, the layout's own used
    /// rectangle is as wide as its container, whatever the lines take.
    private var longestLine: CGFloat {
        var longest: CGFloat = 0
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { _, used, _, _, _ in
            longest = max(longest, used.width)
        }
        return longest
    }

    /// How wide the longest line is, for text whose lines don't wrap.
    var naturalWidth: CGFloat {
        layout.ensureLayout(for: container)
        return layout.usedRect(for: container).maxX.rounded(.up)
    }

    /// Marks the places `newer` looks for, and brings its current one into view.
    func mark(_ newer: OrbitAskFound) {
        guard newer != found else { return }
        found = newer
        layout.found = newer.words.isEmpty ? [] : Self.places(of: newer.words, in: storage.string)
        layout.current = newer.current.flatMap { layout.found.indices.contains($0) ? layout.found[$0] : nil }
        redraw()
        guard let place = layout.current else { return }
        layout.ensureLayout(forCharacterRange: place)
        let glyphs = layout.glyphRange(forCharacterRange: place, actualCharacterRange: nil)
        let box = layout.boundingRect(forGlyphRange: glyphs, in: container).insetBy(dx: -20, dy: -80)
        // After the chat has brought its turn in.
        Task { @MainActor [weak self] in self?.reveal(box) }
    }

    /// Where the letters in `range` lie, line by line, and with `clipped` only those on show.
    func lines(of range: NSRange, clipped: Bool = true) -> [CGRect] {
        guard range.length > 0, NSMaxRange(range) <= storage.length else { return [] }
        layout.ensureLayout(forCharacterRange: range)
        var lines: [CGRect] = []
        layout.enumerateEnclosingRects(
            forGlyphRange: layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil),
            withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container
        ) { rect, _ in
            let line = clipped ? rect.intersection(self.shownRect) : rect
            if line.width > 0, line.height > 0 { lines.append(line) }
        }
        return lines
    }

    /// The link at `point`, and the letters it covers.
    func link(at point: CGPoint) -> (url: URL, range: NSRange)? {
        guard storage.length > 0 else { return nil }
        let index = layout.characterIndex(for: point, in: container, fractionOfDistanceBetweenInsertionPoints: nil)
        var range = NSRange()
        guard index < storage.length,
            let link = storage.attribute(
                .link, at: index, longestEffectiveRange: &range, in: NSRange(location: 0, length: storage.length))
                as? URL,
            lines(of: range).contains(where: { $0.contains(point) })
        else { return nil }
        return (link, range)
    }

    /// The inline file reference at `point`, if any.
    func fileLink(at point: CGPoint) -> (mark: OrbitAskFileMark, url: URL, range: NSRange)? {
        guard storage.length > 0 else { return nil }
        let index = layout.characterIndex(for: point, in: container, fractionOfDistanceBetweenInsertionPoints: nil)
        var range = NSRange()
        guard index < storage.length,
            let mark = storage.attribute(
                .orbitFile, at: index, longestEffectiveRange: &range,
                in: NSRange(location: 0, length: storage.length)) as? OrbitAskFileMark,
            let url = storage.attribute(.link, at: index, effectiveRange: nil) as? URL,
            lines(of: range).contains(where: { $0.insetBy(dx: -2, dy: -2).contains(point) })
        else { return nil }
        return (mark, url, range)
    }

    /// The letter nearest `point`, counted so that the end is one past the last.
    func letter(at point: CGPoint) -> Int {
        var part: CGFloat = 0
        let letter = layout.characterIndex(
            for: point, in: container, fractionOfDistanceBetweenInsertionPoints: &part)
        return min(letter + (part > 0.5 ? 1 : 0), storage.length)
    }

    /// Where `words` are in `text`, whatever icons stand between them.
    static func places(of words: String, in text: String) -> [NSRange] {
        let parts = text.components(separatedBy: OrbitAskSiteMark.letter)
        guard parts.count == 1 else {
            // Where each icon would be without the ones before it.
            let marks = parts.dropLast().reduce(into: [Int]()) { $0.append(($0.last ?? 0) + $1.utf16.count) }
            return places(of: words, in: parts.joined()).map { place in
                let start = place.location + marks.count { $0 <= place.location }
                let end = NSMaxRange(place) + marks.count { $0 < NSMaxRange(place) }
                return NSRange(location: start, length: end - start)
            }
        }
        let text = text as NSString
        var places: [NSRange] = []
        var start = 0
        while start < text.length {
            let place = text.range(
                of: words, options: [.caseInsensitive, .diacriticInsensitive],
                range: NSRange(location: start, length: text.length - start))
            guard place.location != NSNotFound else { break }
            places.append(place)
            start = NSMaxRange(place)
        }
        return places
    }

    /// The text in `range` as another app takes it, with markers and equations spelled out.
    func plainText(in range: NSRange) -> String {
        Self.plainText(of: storage.attributedSubstring(from: range))
    }

    /// The plain-text representation of `attributed`, honoring `.orbitSource` markers and line breaks.
    static func plainText(of attributed: NSAttributedString) -> String {
        var text = ""
        let fullRange = NSRange(location: 0, length: attributed.length)
        attributed.enumerateAttribute(.orbitSource, in: fullRange) { source, range, _ in
            text += source as? String ?? (attributed.string as NSString).substring(with: range)
        }
        return text.replacing("\u{2028}", with: "\n")
    }

    /// Returns the attributed text in `range` with every HTTP(S) `.link`, `.orbitSource` URL, and bare URL
    /// cleaned through Super Copy, failing closed if `links` is unavailable or preparation fails.
    func sanitizedSelection(in range: NSRange) -> NSAttributedString {
        guard range.location >= 0, range.length > 0, NSMaxRange(range) <= storage.length else {
            return NSAttributedString()
        }
        return Self.sanitizedRichText(storage.attributedSubstring(from: range)) { [weak self] url in
            self?.links?.sites.linkToCopy(url)
        }
    }

    /// Returns the plain text in `range` with every HTTP(S) `.link`, `.orbitSource` URL, and bare URL
    /// cleaned through Super Copy, failing closed if `links` is unavailable or preparation fails.
    func sanitizedPlainText(in range: NSRange) -> String {
        Self.plainText(of: sanitizedSelection(in: range))
    }

    /// Finds explicit `http://` and `https://` URL ranges in `text` in a single linear pass, tracking balanced `[]`
    /// and `()` so IPv6 hosts, nested query brackets (`bbox=[[1,2],[3,4]]`), and parenthesized paths stay intact
    /// without merging adjacent Markdown URLs.
    private static func explicitWebURLRanges(in text: NSString) -> [NSRange] {
        let length = text.length
        guard length >= 7 else { return [] }
        var ranges: [NSRange] = []
        var searchStart = 0
        while searchStart < length {
            let searchRange = NSRange(location: searchStart, length: length - searchStart)
            let sep = text.range(of: "://", range: searchRange)
            guard sep.location != NSNotFound else { return ranges }
            guard let schemeStart = Self.schemeStart(beforeColonAt: sep.location, in: text) else {
                searchStart = NSMaxRange(sep)
                continue
            }
            let afterScheme = NSMaxRange(sep)
            var cursor = afterScheme
            var bracketDepth = 0
            var parenDepth = 0
            var pastAuthority = false
            var firstUnmatchedCloser: Int?
            while cursor < length {
                let unit = text.character(at: cursor)
                if unit == 0x2060 || Self.isExplicitURLStopUnit(unit) { break }
                if let closer = firstUnmatchedCloser, unit == 0x3A,
                    cursor + 2 < length,
                    text.character(at: cursor + 1) == 0x2F,
                    text.character(at: cursor + 2) == 0x2F,
                    let nestedStart = Self.schemeStart(beforeColonAt: cursor, in: text),
                    nestedStart > closer,
                    text.character(at: nestedStart - 1) == 0x28 || text.character(at: nestedStart - 1) == 0x5B
                {
                    cursor = closer
                    break
                }
                if unit == 0x2F || unit == 0x3F || unit == 0x23 {  // / ? #
                    pastAuthority = true
                }
                if unit == 0x5B {  // '['
                    bracketDepth += 1
                } else if unit == 0x5D {  // ']'
                    if bracketDepth > 0 {
                        bracketDepth -= 1
                    } else if !pastAuthority || Self.isClosingDelimiterBoundary(at: cursor + 1, in: text) {
                        break
                    } else if firstUnmatchedCloser == nil {
                        firstUnmatchedCloser = cursor
                    }
                } else if unit == 0x28 {  // '('
                    parenDepth += 1
                } else if unit == 0x29 {  // ')'
                    if parenDepth > 0 {
                        parenDepth -= 1
                    } else if !pastAuthority || Self.isClosingDelimiterBoundary(at: cursor + 1, in: text) {
                        break
                    } else if firstUnmatchedCloser == nil {
                        firstUnmatchedCloser = cursor
                    }
                }
                cursor += 1
            }
            var end = cursor
            while end > afterScheme, Self.isTrailingSentenceUnit(text.character(at: end - 1)) {
                end -= 1
            }
            if end > afterScheme {
                ranges.append(NSRange(location: schemeStart, length: end - schemeStart))
            }
            searchStart = max(cursor, afterScheme)
        }
        return ranges
    }

    private static func schemeStart(beforeColonAt colon: Int, in text: NSString) -> Int? {
        if colon >= 5,
            text.compare("https", options: [.caseInsensitive], range: NSRange(location: colon - 5, length: 5))
                == .orderedSame
        {
            return colon - 5
        }
        if colon >= 4,
            text.compare("http", options: [.caseInsensitive], range: NSRange(location: colon - 4, length: 4))
                == .orderedSame
        {
            return colon - 4
        }
        return nil
    }

    private static func isExplicitURLStopUnit(_ unit: unichar) -> Bool {
        if let scalar = UnicodeScalar(unit), CharacterSet.whitespacesAndNewlines.contains(scalar) { return true }
        switch unit {
        case 0x22, 0x3C, 0x3E, 0x5C, 0x5E, 0x60, 0x7B, 0x7C, 0x7D:  // " < > \ ^ ` { | }
            return true
        default:
            return false
        }
    }

    private static func isClosingDelimiterBoundary(at index: Int, in text: NSString) -> Bool {
        guard index < text.length else { return true }
        let unit = text.character(at: index)
        if unit == 0x2060 || isExplicitURLStopUnit(unit)
            || unit == 0x28 || unit == 0x5B || unit == 0x29 || unit == 0x5D
        {
            return true
        }
        guard isTrailingSentenceUnit(unit) else { return false }
        guard index + 1 < text.length else { return true }
        let next = text.character(at: index + 1)
        return next == 0x2060 || isExplicitURLStopUnit(next)
            || next == 0x28 || next == 0x5B || next == 0x29 || next == 0x5D
    }

    private static func isTrailingSentenceUnit(_ unit: unichar) -> Bool {
        switch unit {
        case 0x21, 0x2C, 0x2E, 0x3A, 0x3B, 0x3F:  // ! , . : ; ?
            return true
        default:
            return false
        }
    }

    /// Cleans every HTTP(S) `.link` attribute, `.orbitSource` URL, and bare URL text through
    /// `prepareLink`, failing closed when preparation fails so neither RTF nor plain text leaks
    /// raw tracking parameters.
    static func sanitizedRichText(
        _ source: NSAttributedString,
        prepareLink: (URL) -> BrowserCopiedLink?
    ) -> NSAttributedString {
        guard source.length > 0 else { return source }
        let mutable = NSMutableAttributedString(attributedString: source)
        let fullRange = NSRange(location: 0, length: mutable.length)
        var replacements: [(range: NSRange, rawURL: URL, cleanedURL: URL?)] = []
        mutable.enumerateAttribute(.link, in: fullRange) { value, range, _ in
            guard let rawURL = value as? URL ?? (value as? String).flatMap(URL.init(string:)),
                rawURL.webScheme != nil
            else { return }
            replacements.append((range, rawURL, prepareLink(rawURL)?.url))
        }
        let markUnit = (OrbitAskSiteMark.letter as NSString).character(at: 0)
        for entry in replacements.reversed() {
            let range = entry.range
            let rawString = entry.rawURL.absoluteString
            let decodedRaw = rawString.removingPercentEncoding
            var subSources: [(range: NSRange, value: String)] = []
            mutable.enumerateAttribute(.orbitSource, in: range) { value, subRange, _ in
                guard let sourceValue = value as? String, !sourceValue.isEmpty else { return }
                subSources.append((subRange, sourceValue))
            }
            if let cleanedURL = entry.cleanedURL {
                let cleanedString = cleanedURL.absoluteString
                mutable.addAttribute(.link, value: cleanedURL, range: range)
                for (subRange, sourceValue) in subSources {
                    if Self.matchesWebURL(sourceValue, rawURL: entry.rawURL) {
                        mutable.addAttribute(.orbitSource, value: cleanedString, range: subRange)
                    } else if let sourceURL = Self.parseURLWithPathOrScheme(sourceValue) {
                        if let cleanedSource = prepareLink(sourceURL)?.url?.absoluteString {
                            mutable.addAttribute(.orbitSource, value: cleanedSource, range: subRange)
                        } else {
                            mutable.removeAttribute(.orbitSource, range: subRange)
                        }
                    } else if sourceValue.contains(rawString) {
                        mutable.addAttribute(
                            .orbitSource, value: sourceValue.replacing(rawString, with: cleanedString), range: subRange)
                    } else if let decodedRaw, decodedRaw != rawString, sourceValue.contains(decodedRaw) {
                        mutable.addAttribute(
                            .orbitSource, value: sourceValue.replacing(decodedRaw, with: cleanedString), range: subRange
                        )
                    }
                }
            } else {
                mutable.removeAttribute(.link, range: range)
                for (subRange, sourceValue) in subSources {
                    let containsDecoded = decodedRaw.map { $0 != rawString && sourceValue.contains($0) } ?? false
                    if Self.matchesWebURL(sourceValue, rawURL: entry.rawURL) || Self.parseWebURL(sourceValue) != nil
                        || sourceValue.contains(rawString) || containsDecoded
                    {
                        mutable.removeAttribute(.orbitSource, range: subRange)
                    }
                }
            }
            let nsString = mutable.string as NSString
            var visibleStart = range.location
            var visibleEnd = NSMaxRange(range)
            while visibleStart < visibleEnd, nsString.character(at: visibleStart) == markUnit {
                visibleStart += 1
            }
            while visibleEnd > visibleStart, nsString.character(at: visibleEnd - 1) == markUnit {
                visibleEnd -= 1
            }
            if visibleEnd > visibleStart {
                let visibleRange = NSRange(location: visibleStart, length: visibleEnd - visibleStart)
                let shown = nsString.substring(with: visibleRange)
                if Self.matchesWebURL(shown, rawURL: entry.rawURL) {
                    if let cleanedURL = entry.cleanedURL {
                        if cleanedURL != entry.rawURL {
                            mutable.replaceCharacters(in: visibleRange, with: cleanedURL.absoluteString)
                        }
                    } else {
                        let fallback = entry.rawURL.host() ?? ""
                        if shown.lowercased() != fallback.lowercased() {
                            mutable.replaceCharacters(in: visibleRange, with: fallback)
                        }
                    }
                } else if let shownURL = Self.parseURLWithPathOrScheme(shown) {
                    let cleaned = prepareLink(shownURL)?.url
                    if let cleaned {
                        if cleaned != shownURL {
                            mutable.replaceCharacters(in: visibleRange, with: cleaned.absoluteString)
                        }
                    } else {
                        mutable.replaceCharacters(in: visibleRange, with: shownURL.host() ?? "")
                    }
                }
            }
        }
        // Also clean any standalone `.orbitSource` explicit web URLs outside `.link` runs without touching
        // list markers ("1. ") or equations ("$x=1.5$").
        var sourceReplacements: [(range: NSRange, cleaned: String?)] = []
        mutable.enumerateAttribute(.orbitSource, in: NSRange(location: 0, length: mutable.length)) { value, range, _ in
            guard let text = value as? String,
                !text.contains(where: \.isWhitespace),
                let rawURL = URL(string: text, encodingInvalidCharacters: true),
                rawURL.webScheme != nil
            else { return }
            sourceReplacements.append((range, prepareLink(rawURL)?.url?.absoluteString))
        }
        for entry in sourceReplacements.reversed() {
            if let cleaned = entry.cleaned {
                mutable.addAttribute(.orbitSource, value: cleaned, range: entry.range)
            } else {
                mutable.removeAttribute(.orbitSource, range: entry.range)
            }
        }
        // Also sanitize explicit HTTP(S) URLs appearing directly in visible text (such as unattributed code/prose
        // or URLs embedded inside a Markdown link's label).
        let visibleText = mutable.string as NSString
        for range in Self.explicitWebURLRanges(in: visibleText).reversed() {
            let candidate = visibleText.substring(with: range)
            guard let rawURL = URL(string: candidate, encodingInvalidCharacters: true),
                rawURL.webScheme != nil
            else { continue }
            let replacement = prepareLink(rawURL)?.url?.absoluteString ?? (rawURL.host() ?? "")
            if replacement != candidate {
                mutable.replaceCharacters(in: range, with: replacement)
            }
        }
        return mutable
    }

    /// Parses an explicit HTTP(S) URL or a schemeless URL that includes a path or query, so ordinary dotted
    /// labels like "Next.js", "README.md", or "reuters.com" are never rewritten as URLs.
    private static func parseURLWithPathOrScheme(_ candidate: String) -> URL? {
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("://") || trimmed.contains("/") || trimmed.contains("?") else { return nil }
        return parseWebURL(trimmed)
    }

    private static func parseWebURL(_ candidate: String) -> URL? {
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }
        if let direct = URL(string: trimmed, encodingInvalidCharacters: true), direct.webScheme != nil {
            return direct
        }
        if !trimmed.contains("://"), trimmed.contains("."),
            let inferred = URL(string: "http://\(trimmed)", encodingInvalidCharacters: true),
            inferred.host()?.contains(".") == true
        {
            return inferred
        }
        return nil
    }

    private static func matchesWebURL(_ candidate: String, rawURL: URL) -> Bool {
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        let decoded = rawURL.absoluteString.removingPercentEncoding
        if trimmed == rawURL.absoluteString || trimmed == decoded
            || "http://\(trimmed)" == decoded || "https://\(trimmed)" == decoded
        {
            return true
        }
        guard let parsed = parseWebURL(trimmed) else { return false }
        if parsed == rawURL { return true }
        if rawURL.scheme?.lowercased() == "https",
            let httpsCandidate = URL(string: "https://\(trimmed)", encodingInvalidCharacters: true),
            httpsCandidate == rawURL
        {
            return true
        }
        return false
    }

    /// Wraps the text for the width it is shown in, whatever width it was last measured for.
    func fitContainer() {
        layout.lineWidth = bounds.width
        guard !isMeasuring, shape.wraps, bounds.width > 0, container.size.width != bounds.width else { return }
        container.size.width = bounds.width
    }
}
