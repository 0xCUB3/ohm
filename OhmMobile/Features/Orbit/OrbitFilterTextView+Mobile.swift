import SwiftUI
import UIKit

extension OrbitFilterTextView: UIViewRepresentable {
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView(usingTextLayoutManager: true)
        view.isEditable = isEditable
        view.isFindInteractionEnabled = true
        view.autocorrectionType = .no
        view.autocapitalizationType = .none
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.spellCheckingType = .no
        view.adjustsFontForContentSizeCategory = true
        view.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(
            for: .monospacedSystemFont(ofSize: 13, weight: .regular))
        view.textColor = .label
        view.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        view.text = text
        view.delegate = context.coordinator
        view.accessibilityLabel = String(localized: "Filter rules")
        prepare(view.textLayoutManager, context.coordinator)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        if view.text != text { view.text = text }
        if let range = update(context.coordinator) {
            view.becomeFirstResponder()
            view.selectedRange = range
            view.scrollRangeToVisible(range)
        }
    }
}

extension OrbitFilterTextView.Coordinator: UITextViewDelegate {
    func textViewDidChange(_ view: UITextView) { changed(to: view.text) }
}

extension OrbitFilterRuleColor {
    /// The part's color, which follows the light and the dark.
    var platformColor: UIColor {
        switch self {
        case .comment: .secondaryLabel
        case .site: .systemBlue
        case .separator: .systemPurple
        case .exception: .systemGreen
        case .option: .systemOrange
        case .problem: .systemRed
        }
    }
}
