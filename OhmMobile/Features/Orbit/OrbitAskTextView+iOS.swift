import SwiftUI
import UIKit

typealias OrbitAskPlatformTextView = UITextView
typealias OrbitPlatformColor = UIColor
typealias OrbitPlatformFont = UIFont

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

    func redraw() { setNeedsDisplay() }
    func textChanged() { setNeedsLayout() }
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
        let cut = OrbitAskText.Cut(above: contentOffset.y > 1, below: below > 1)
        // Laying out is no time to change what the view around it shows.
        Task { @MainActor [weak self] in self?.onCut?(cut) }
    }
}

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
        let take = UIAction(title: String(localized: "Quote in Message"), image: UIImage(systemName: "text.quote")) {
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
