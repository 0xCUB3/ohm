import SwiftUI

/// The system's own text view with Ask's text in it, for reading, selecting and copying.
final class OrbitAskTextView: OrbitAskPlatformTextView {
    // MARK: - Variables

    var openURL: ((URL) -> Void)?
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

    /// Wraps the text for the width it is shown in, whatever width it was last measured for.
    func fitContainer() {
        layout.lineWidth = bounds.width
        guard !isMeasuring, shape.wraps, bounds.width > 0, container.size.width != bounds.width else { return }
        container.size.width = bounds.width
    }
}
