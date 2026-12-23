import AppKit
import SwiftUI

extension OrbitFilterTextView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.isEditable = isEditable
        view.isRichText = false
        view.allowsUndo = true
        view.usesFindBar = true
        view.isIncrementalSearchingEnabled = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        view.textColor = .textColor
        view.textContainerInset = NSSize(width: 4, height: 6)
        view.string = text
        view.delegate = context.coordinator
        view.setAccessibilityLabel(String(localized: "Filter rules"))
        scroll.borderType = .noBorder
        prepare(view.textLayoutManager, context.coordinator)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        if view.string != text { view.string = text }
        if let range = update(context.coordinator) {
            view.setSelectedRange(range)
            view.scrollRangeToVisible(range)
            view.window?.makeFirstResponder(view)
        }
    }
}

extension OrbitFilterTextView.Coordinator: NSTextViewDelegate {
    func textDidChange(_ notification: Notification) {
        guard let view = notification.object as? NSTextView else { return }
        changed(to: view.string)
    }
}

extension OrbitFilterRuleColor {
    /// The part's color, which follows the light and the dark.
    var platformColor: NSColor {
        switch self {
        case .comment: .secondaryLabelColor
        case .site: .systemBlue
        case .separator: .systemPurple
        case .exception: .systemGreen
        case .option: .systemOrange
        case .problem: .systemRed
        }
    }
}
