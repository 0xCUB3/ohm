import ObjectiveC
import OhmCore
import SwiftUI
import UIKit

typealias OrbitAskPlatformTextView = UITextView
typealias OrbitPlatformColor = UIColor
typealias OrbitPlatformFont = UIFont
typealias OrbitPlatformView = UIView

extension OrbitAskText: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let text = OrbitAskTextView(shape: shape)
        return shape.wraps ? text : OrbitAskTextScroller(text)
    }

    func updateUIView(_ view: UIView, context: Context) {
        Self.text(in: view).map { update($0, in: context.environment) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIView, context: Context) -> CGSize? {
        Self.text(in: uiView).flatMap { size(of: $0, in: proposal) }
    }

    private static func text(in view: UIView) -> OrbitAskTextView? {
        view as? OrbitAskTextView ?? (view as? OrbitAskTextScroller)?.text
    }
}

extension OrbitAskTextView {
    // MARK: - Actions

    func configure() {
        isEditable = false
        isSelectable = true
        isScrollEnabled = shape.isBox && shape.wraps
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
        guard range.length > 0, NSMaxRange(range) <= storage.length else { return }
        let sanitized = Self.sanitizedRichText(storage.attributedSubstring(from: range)) { [weak self] url in
            self?.links?.sites.linkToCopy(url)
        }
        let rich = try? sanitized.data(
            from: NSRange(location: 0, length: sanitized.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        var item: [String: Any] = ["public.utf8-plain-text": Self.plainText(of: sanitized)]
        item["public.rtf"] = rich
        UIPasteboard.general.setItems([item])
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
                    let replacement = entry.cleanedURL?.absoluteString ?? (entry.rawURL.host() ?? "")
                    mutable.replaceCharacters(in: visibleRange, with: replacement)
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
        return mutable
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

    /// Builds the context menu for an HTTP(S) link in Ask prose. Open preserves the
    /// original navigation target, while Copy Link and Share use Super Copy and are
    /// omitted when link preparation fails.
    static func webLinkMenu(
        for url: URL,
        copied: BrowserCopiedLink?,
        onOpen: @escaping (URL) -> Void,
        onCopy: @escaping (BrowserCopiedLink) -> Void,
        onShare: @escaping (URL) -> Void
    ) -> UIMenu {
        var actions: [UIMenuElement] = [
            UIAction(title: String(localized: "Open"), image: UIImage(systemName: "safari")) { _ in
                onOpen(url)
            }
        ]
        if let copied, let cleanedURL = copied.url {
            actions.append(
                UIAction(title: String(localized: "Copy Link"), image: UIImage(systemName: "doc.on.doc")) { _ in
                    onCopy(copied)
                })
            actions.append(
                UIAction(title: String(localized: "Share…"), image: UIImage(systemName: "square.and.arrow.up")) { _ in
                    onShare(cleanedURL)
                })
        }
        return UIMenu(children: actions)
    }

    private static func item(_ action: OrbitAskTextAction) -> UIAction {
        UIAction(title: action.title, image: UIImage(systemName: action.symbol)) { _ in action.perform() }
    }

    /// Where it is in the window.
    var place: CGRect { convert(CGRect(origin: contentOffset, size: bounds.size), to: nil) }
    var shownRect: CGRect { bounds }
    var ownSelection: NSRange? { selectedRange }

    func deselect() { selectedTextRange = nil }

    /// Scrolls the chat until `rect` is near its top, `margin` below it or with what came before it still in view.
    func bring(_ rect: CGRect, below margin: CGFloat?, animated: Bool) {
        if isScrollEnabled { scrollRectToVisible(rect, animated: false) }
        var parent = superview
        while let view = parent {
            if let chat = view as? UIScrollView, chat.isScrollEnabled, chat.contentSize.height > chat.bounds.height {
                let insets = chat.adjustedContentInset
                let shown = chat.bounds.height - insets.top - insets.bottom
                let top = convert(rect, to: chat).minY - insets.top - (margin ?? min(120, shown / 3))
                let last = chat.contentSize.height - chat.bounds.height + insets.bottom
                chat.setContentOffset(
                    CGPoint(x: chat.contentOffset.x, y: max(-insets.top, min(top, last))), animated: animated)
                return
            }
            parent = view.superview
        }
    }

    func redraw() { setNeedsDisplay() }
    func textChanged() {
        (superview as? OrbitAskTextScroller)?.invalidateNaturalWidth()
        setNeedsLayout()
    }
    private func goToEnd() { contentOffset.y = max(0, contentSize.height - bounds.height) }

    func reveal(_ rect: CGRect) {
        var parent: UIView? = self
        while let view = parent {
            if let scroll = view as? UIScrollView, scroll.isScrollEnabled {
                scroll.scrollRectToVisible(convert(rect, to: scroll), animated: false)
            }
            parent = view.superview
        }
    }

    func tellCut() {
        guard isScrollEnabled else { return }
        let below = contentSize.height - bounds.height - contentOffset.y
        if isDragging || isDecelerating { isAtEnd = below <= 8 }
        guard onCut != nil else { return }
        let cut = OrbitAskText.Cut(above: contentOffset.y > 1, below: below > 1)
        let state = cutState
        guard cut != (state.pending ?? state.last) else { return }
        state.pending = cut
        guard !state.isScheduled else { return }
        state.isScheduled = true
        // Laying out is no time to change what the view around it shows.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let state = self.cutState
            state.isScheduled = false
            guard let next = state.pending, next != state.last else {
                state.pending = nil
                return
            }
            state.last = next
            state.pending = nil
            self.onCut?(next)
        }
    }

    @MainActor
    private final class CutState {
        var last: OrbitAskText.Cut?
        var pending: OrbitAskText.Cut?
        var isScheduled = false
    }

    private static var cutStateKey: UInt8 = 0

    private var cutState: CutState {
        if let existing = objc_getAssociatedObject(self, &Self.cutStateKey) as? CutState { return existing }
        let created = CutState()
        objc_setAssociatedObject(self, &Self.cutStateKey, created, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return created
    }
}

extension OrbitAskTextView: UITextViewDelegate {
    func textView(_ textView: UITextView, primaryActionFor item: UITextItem, defaultAction: UIAction) -> UIAction? {
        guard case .link(let url) = item.content else { return defaultAction }
        return UIAction { [weak self] _ in self?.openURL?(url) }
    }

    func textView(_ textView: UITextView, menuConfigurationFor item: UITextItem, defaultMenu: UIMenu)
        -> UITextItem.MenuConfiguration?
    {
        guard case .link(let url) = item.content else {
            return UITextItem.MenuConfiguration(menu: defaultMenu)
        }
        if ChatFileLink(url: url) != nil {
            let open = UIAction(title: String(localized: "Open"), image: UIImage(systemName: "doc")) { [weak self] _ in
                self?.openURL?(url)
            }
            let copy = UIAction(title: String(localized: "Copy Link"), image: UIImage(systemName: "doc.on.doc")) { _ in
                UIPasteboard.general.string = url.absoluteString
            }
            return UITextItem.MenuConfiguration(menu: UIMenu(children: [open, copy]))
        }
        guard url.webScheme != nil else {
            return UITextItem.MenuConfiguration(menu: defaultMenu)
        }
        let menu = Self.webLinkMenu(
            for: url,
            copied: links?.sites.linkToCopy(url),
            onOpen: { [weak self] target in self?.openURL?(target) },
            onCopy: { link in
                if BrowserPageLinkClipboard.copy(link) { BrowserNoticeCenter.shared.post(.urlCopied) }
            },
            onShare: { cleanedURL in
                MobileBrowserDialogPresenter.present(
                    UIActivityViewController(activityItems: [cleanedURL], applicationActivities: nil))
            }
        )
        return UITextItem.MenuConfiguration(menu: menu)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { tellCut() }

    func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement])
        -> UIMenu?
    {
        guard range.length > 0 else { return nil }
        let quote = OrbitAskTextAction(title: String(localized: "Quote"), symbol: "text.quote") { [weak self] in
            self.map { $0.quoting?.quote(from: $0) }
        }
        let own = (quoting?.canQuote(in: self) == true ? [quote] : []) + actions
        return UIMenu(
            children: own.prefix(1).map(Self.item) + suggestedActions + own.dropFirst().map(Self.item))
    }
}

/// Text whose lines don't wrap, which scrolls sideways.
final class OrbitAskTextScroller: UIScrollView {
    // MARK: - Variables

    let text: OrbitAskTextView
    private var textRevision = 0
    private var cachedRevision = -1
    private var cachedFontSize: CGFloat = -1
    private var cachedNaturalWidth: CGFloat = 0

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

    func invalidateNaturalWidth() {
        textRevision += 1
        setNeedsLayout()
    }

    private func naturalWidth() -> CGFloat {
        let fontSize =
            (text.storage.length > 0
                ? (text.storage.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)?.pointSize : nil)
            ?? text.font?.pointSize ?? 0
        if cachedRevision == textRevision, cachedFontSize == fontSize { return cachedNaturalWidth }
        let width = text.naturalWidth
        cachedRevision = textRevision
        cachedFontSize = fontSize
        cachedNaturalWidth = width
        return width
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = CGSize(width: max(bounds.width, naturalWidth()), height: bounds.height)
        guard text.frame.size != size else { return }
        text.frame.size = size
        contentSize = size
    }
}

extension OrbitAskSpace: UIViewRepresentable {
    func makeUIView(context: Context) -> OrbitAskSpaceView { make() }
    func updateUIView(_ view: OrbitAskSpaceView, context: Context) {}
}

extension OrbitAskSpaceView {
    /// Ticks with the display.
    static func clock(target: Any, selector: Selector) -> CADisplayLink? {
        CADisplayLink(target: target, selector: selector)
    }
}
