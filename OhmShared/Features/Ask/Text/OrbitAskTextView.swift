import SwiftUI

#if os(macOS)
    typealias OrbitAskPlatformTextView = NSTextView
#else
    typealias OrbitAskPlatformTextView = UITextView
#endif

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

    private let shape: OrbitAskText.Shape
    private let storage = NSTextStorage()
    private let layout = OrbitAskTextLayout()
    private let container: NSTextContainer
    private var parts: [NSAttributedString] = []
    private var heights: [CGFloat: CGFloat] = [:]
    private var found = OrbitAskFound()
    /// Whether the text is laid out for a width it isn't shown in, which the system's view answers by resizing itself.
    private var isMeasuring = false
    /// Whether the end is where the person left the text. A box that follows opens there.
    private var isAtEnd = true
    private var wasScrolled = false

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
    fileprivate func plainText(in range: NSRange) -> String {
        var text = ""
        storage.enumerateAttribute(.orbitSource, in: range) { source, range, _ in
            text += source as? String ?? (storage.string as NSString).substring(with: range)
        }
        return text.replacing("\u{2028}", with: "\n")
    }

    /// Wraps the text for the width it is shown in, whatever width it was last measured for.
    private func fitContainer() {
        layout.lineWidth = bounds.width
        guard !isMeasuring, shape.wraps, bounds.width > 0, container.size.width != bounds.width else { return }
        container.size.width = bounds.width
    }

    // MARK: - Actions - The Mac

    #if os(macOS)
        private func configure() {
            isEditable = false
            isSelectable = true
            drawsBackground = false
            textContainerInset = .zero
            isRichText = true
            usesFontPanel = false
            writingToolsBehavior = .none
            linkTextAttributes = [.foregroundColor: NSColor.controlAccentColor, .cursor: NSCursor.pointingHand]
            isAutomaticLinkDetectionEnabled = false
            delegate = self
            let isBox = shape != .flow
            container.widthTracksTextView = false
            isVerticallyResizable = isBox
            isHorizontallyResizable = !shape.wraps
            maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
            autoresizingMask = isBox && shape.wraps ? [.width] : []
        }

        override func setFrameSize(_ size: NSSize) {
            super.setFrameSize(size)
            fitContainer()
        }

        override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string, .rtf] }

        override func writeSelection(to pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
            guard type == .string else { return super.writeSelection(to: pasteboard, type: type) }
            return pasteboard.setString(plainText(in: selectedRange()), forType: .string)
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            let menu = super.menu(for: event)
            // Nothing here is edited, and the system's own Copy Link would hand out an address with its trackers.
            for item in menu?.items ?? [] where item.isForEditing || item.does("opyLink") { menu?.removeItem(item) }
            if quote != nil, selectedRange().length > 0 {
                let item = NSMenuItem(
                    title: String(localized: "Quote in Message"), action: #selector(quoteSelection), keyEquivalent: "")
                item.image = NSImage(systemSymbolName: "text.quote", accessibilityDescription: nil)
                item.target = self
                menu?.insertItem(item, at: 0)
                menu?.insertItem(.separator(), at: 1)
            }
            return menu
        }

        @objc private func quoteSelection() { quote?(plainText(in: selectedRange())) }

        private func redraw() { needsDisplay = true }
        private func reveal(_ rect: CGRect) { scrollToVisible(rect) }
        private var scroller: OrbitAskTextScroller? { enclosingScrollView as? OrbitAskTextScroller }

        private func textChanged() {
            guard let scroller, followsEnd, isAtEnd else { return tellCut() }
            scroller.layoutSubtreeIfNeeded()
            scrollToEndOfDocument(nil)
            tellCut()
        }

        private var below: CGFloat { frame.height - (scroller?.contentView.bounds.maxY ?? frame.height) }

        /// Says which ends the box cuts off, once the person or the text moved it.
        fileprivate func tellCut() {
            guard let clip = scroller?.contentView else { return }
            onCut?(.init(above: clip.bounds.minY > 1, below: below > 1))
        }

        /// Only the person leaves the end, or comes back to it.
        fileprivate func personScrolled() { (wasScrolled, isAtEnd) = (true, below <= 8) }

        /// Keeps a box where it opened, at its end or its start, as it gets its size, until the person scrolls it.
        fileprivate func settle() {
            if followsEnd, isAtEnd { scrollToEndOfDocument(nil) } else if !wasScrolled { scroll(.zero) }
            tellCut()
        }
    #endif

    // MARK: - Actions - iPhone and iPad

    #if os(iOS)
        private func configure() {
            isEditable = false
            isSelectable = true
            isScrollEnabled = shape != .flow && shape.wraps
            backgroundColor = .clear
            textContainerInset = .zero
            alwaysBounceVertical = false
            adjustsFontForContentSizeCategory = false
            container.widthTracksTextView = false
            delegate = self
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            fitContainer()
            if isScrollEnabled, followsEnd, isAtEnd, !isDragging { goToEnd() }
            tellCut()
        }

        override func copy(_ sender: Any?) {
            let range = selectedRange
            let rich = try? storage.attributedSubstring(from: range).data(
                from: NSRange(location: 0, length: range.length),
                documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
            var item: [String: Any] = ["public.utf8-plain-text": plainText(in: range)]
            item["public.rtf"] = rich
            UIPasteboard.general.setItems([item])
        }

        private func redraw() { setNeedsDisplay() }
        private func textChanged() { setNeedsLayout() }
        private func goToEnd() { contentOffset.y = max(0, contentSize.height - bounds.height) }

        private func reveal(_ rect: CGRect) {
            var parent: UIView? = self
            while let view = parent {
                if let scroll = view as? UIScrollView, scroll.isScrollEnabled {
                    scroll.scrollRectToVisible(convert(rect, to: scroll), animated: false)
                }
                parent = view.superview
            }
        }

        fileprivate func tellCut() {
            guard isScrollEnabled else { return }
            let below = contentSize.height - bounds.height - contentOffset.y
            if isDragging || isDecelerating { isAtEnd = below <= 8 }
            let cut = OrbitAskText.Cut(above: contentOffset.y > 1, below: below > 1)
            // Laying out is no time to change what the view around it shows.
            Task { @MainActor [weak self] in self?.onCut?(cut) }
        }
    #endif
}

#if os(macOS)
    extension OrbitAskTextView: NSTextViewDelegate {
        func textView(_ textView: NSTextView, clickedOnLink link: Any, at index: Int) -> Bool {
            guard let url = link as? URL ?? (link as? String).flatMap(URL.init(string:)) else { return false }
            openURL?(url)
            return true
        }
    }

    extension NSMenuItem {
        fileprivate func does(_ name: String) -> Bool {
            action.map { NSStringFromSelector($0).contains(name) } == true
        }

        /// Whether the system offers it to change text.
        fileprivate var isForEditing: Bool {
            ["cut:", "paste", "uickLook"].contains(where: does)
                || submenu?.items.contains { item in
                    ["FontPanel", "GuessPanel", "SubstitutionsPanel"].contains(where: item.does)
                } == true
        }
    }

    /// A box of text that scrolls. A gesture it has no use for goes to the chat around it, so the chat never sticks.
    final class OrbitAskTextScroller: NSScrollView {
        // MARK: - Variables

        private let text: OrbitAskTextView
        private var isPassingOn = false

        // MARK: - Initializers

        init(_ text: OrbitAskTextView) {
            self.text = text
            super.init(frame: .zero)
            drawsBackground = false
            hasVerticalScroller = true
            hasHorizontalScroller = true
            autohidesScrollers = true
            scrollerStyle = .overlay
            verticalScrollElasticity = .none
            horizontalScrollElasticity = .none
            documentView = text
            contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(
                self, selector: #selector(moved), name: NSView.boundsDidChangeNotification, object: contentView)
            NotificationCenter.default.addObserver(
                self, selector: #selector(scrolledLive), name: NSScrollView.didLiveScrollNotification, object: self)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        // MARK: - Actions

        @objc private func moved() { text.tellCut() }
        @objc private func scrolledLive() { text.personScrolled() }

        override func setFrameSize(_ size: NSSize) {
            super.setFrameSize(size)
            text.minSize = contentSize
            text.settle()
        }

        override func scrollWheel(with event: NSEvent) {
            if event.phase == .began || (event.phase.isEmpty && event.momentumPhase.isEmpty) {
                isPassingOn = !canScroll(event)
            }
            guard !isPassingOn else {
                nextResponder?.scrollWheel(with: event)
                return
            }
            super.scrollWheel(with: event)
            text.personScrolled()
        }

        private func canScroll(_ event: NSEvent) -> Bool {
            let seen = contentView.bounds
            if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
                return event.scrollingDeltaX > 0 ? seen.minX > 0.5 : seen.maxX < text.frame.width - 0.5
            }
            return event.scrollingDeltaY > 0 ? seen.minY > 0.5 : seen.maxY < text.frame.height - 0.5
        }
    }
#else
    extension OrbitAskTextView: UITextViewDelegate {
        func textView(_ textView: UITextView, primaryActionFor item: UITextItem, defaultAction: UIAction) -> UIAction? {
            guard case .link(let url) = item.content else { return defaultAction }
            return UIAction { [weak self] _ in self?.openURL?(url) }
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) { tellCut() }

        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement])
            -> UIMenu?
        {
            guard let quote, range.length > 0 else { return nil }
            let take = UIAction(title: String(localized: "Quote in Message"), image: UIImage(systemName: "text.quote"))
            {
                [weak self] _ in
                guard let self else { return }
                quote(self.plainText(in: range))
            }
            return UIMenu(children: suggestedActions + [take])
        }
    }

    /// Text whose lines don't wrap, which scrolls sideways.
    final class OrbitAskTextScroller: UIScrollView {
        // MARK: - Variables

        let text: OrbitAskTextView

        // MARK: - Initializers

        init(_ text: OrbitAskTextView) {
            self.text = text
            super.init(frame: .zero)
            alwaysBounceVertical = false
            showsVerticalScrollIndicator = false
            addSubview(text)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        // MARK: - Actions

        override func layoutSubviews() {
            super.layoutSubviews()
            let size = CGSize(width: max(bounds.width, text.naturalWidth), height: bounds.height)
            guard text.frame.size != size else { return }
            text.frame.size = size
            contentSize = size
        }
    }
#endif
