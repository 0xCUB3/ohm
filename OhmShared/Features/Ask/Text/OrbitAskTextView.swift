import SwiftUI

/// The system's own text view with Ask's text in it, for reading, selecting and copying.
final class OrbitAskTextView: OrbitAskPlatformTextView {
    // MARK: - Variables

    var openURL: ((URL) -> Void)?
    var quote: ((String) -> Void)?
    var onCut: ((OrbitAskText.Cut) -> Void)?
    var followsEnd = false
    /// How tall the text may get before it scrolls.
    var tallest = CGFloat.infinity {
        didSet { if tallest != oldValue { heights.removeAll() } }
    }

    let shape: OrbitAskText.Shape
    let storage = NSTextStorage()
    let layout = OrbitAskTextLayout()
    let container: NSTextContainer
    private var parts: [NSAttributedString] = []
    private var heights: [CGFloat: CGFloat] = [:]
    private var found = OrbitAskFound()
    /// Whether the text is laid out for a width it isn't shown in, which the system's view answers by resizing itself.
    private var isMeasuring = false
    /// Whether the end is where the person left the text. A box that follows opens there.
    var isAtEnd = true
    var wasScrolled = false

    // MARK: - Initializers

    init(shape: OrbitAskText.Shape) {
        self.shape = shape
        container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.allowsNonContiguousLayout = shape != .flow
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        super.init(frame: .zero, textContainer: container)
        configure()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // MARK: - Actions - Text

    /// Shows `newer`, setting again only from the first part that isn't as it was.
    func show(_ newer: [NSAttributedString]) {
        let same = zip(parts, newer).prefix { $0 === $1 || $0.isEqual(to: $1) }.count
        guard same < max(parts.count, newer.count) else { return }
        let start = parts[..<same].reduce(0) { $0 + $1.length }
        let changed = NSMutableAttributedString()
        for part in newer[same...] { changed.append(part) }
        storage.beginEditing()
        storage.replaceCharacters(in: NSRange(location: start, length: storage.length - start), with: changed)
        storage.endEditing()
        parts = newer
        heights.removeAll()
        found = OrbitAskFound()
        (layout.found, layout.current) = ([], nil)
        textChanged()
    }

    /// How tall the text is `width` wide, or as much of it as a box shows.
    func height(in width: CGFloat) -> CGFloat {
        if let known = heights[width] { return known }
        isMeasuring = true
        container.size = CGSize(width: shape.wraps ? width : 100_000, height: .greatestFiniteMagnitude)
        var height: CGFloat
        if tallest.isFinite {
            layout.ensureLayout(forBoundingRect: CGRect(x: 0, y: 0, width: width, height: tallest + 1), in: container)
            let isWhole = layout.firstUnlaidCharacterIndex() >= storage.length
            height = isWhole ? min(layout.usedRect(for: container).maxY, tallest) : tallest
        } else {
            layout.ensureLayout(for: container)
            height = layout.usedRect(for: container).maxY
        }
        height = height.rounded(.up)
        heights[width] = height
        isMeasuring = false
        fitContainer()
        return height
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

    static func places(of words: String, in text: String) -> [NSRange] {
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
        var text = ""
        storage.enumerateAttribute(.orbitSource, in: range) { source, range, _ in
            text += source as? String ?? (storage.string as NSString).substring(with: range)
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
