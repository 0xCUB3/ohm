import OhmCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Native `UITextView` prompt editor supporting Return/Command+Return, Dynamic Type, image paste (without triggering
/// iOS's paste notice on menu checks), and iPad drag-and-drop for pictures and files.
struct OrbitMobilePromptEditor: UIViewRepresentable {
    // MARK: - Variables

    @Binding var text: String
    var placeholder: String
    var placeholderColor: UIColor
    @Binding var isFocused: Bool
    var maxLines: Int = 6
    var onSubmit: (_ isAlternate: Bool) -> Void
    var onMoveSelection: (_ delta: Int) -> Bool
    var onEscape: () -> Bool
    var onStop: () -> Bool
    var onImportProviders: ([NSItemProvider]) -> Void
    var onFocusTap: (() -> Void)?

    // MARK: - Actions

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> OrbitMobilePromptTextView {
        let view = OrbitMobilePromptTextView()
        view.delegate = context.coordinator
        view.textDropDelegate = context.coordinator
        view.backgroundColor = .clear
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.textColor = .label
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.isScrollEnabled = false
        view.showsHorizontalScrollIndicator = false
        view.returnKeyType = .default
        view.autocapitalizationType = .sentences
        view.autocorrectionType = .default
        view.keyboardDismissMode = .interactive
        view.setPlaceholder(placeholder, color: placeholderColor)
        view.accessibilityLabel = placeholder
        view.onPasteProviders = { [weak coordinator = context.coordinator] providers in
            coordinator?.parent.onImportProviders(providers)
        }
        view.onSubmit = { [weak coordinator = context.coordinator] isAlternate in
            coordinator?.parent.onSubmit(isAlternate)
        }
        view.onMoveSelection = { [weak coordinator = context.coordinator] delta in
            coordinator?.parent.onMoveSelection(delta) ?? false
        }
        view.onEscape = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onEscape() ?? false
        }
        view.onStop = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onStop() ?? false
        }
        view.text = text
        view.updatePlaceholderVisibility()
        return view
    }

    func updateUIView(_ view: OrbitMobilePromptTextView, context: Context) {
        context.coordinator.parent = self
        if view.text != text, view.markedTextRange == nil {
            view.text = text
            view.updatePlaceholderVisibility()
            view.invalidateIntrinsicContentSize()
        }
        view.setPlaceholder(placeholder, color: placeholderColor)
        view.accessibilityLabel = placeholder
        view.maxLines = maxLines
        if isFocused, !view.isFirstResponder, view.window != nil {
            DispatchQueue.main.async {
                if context.coordinator.parent.isFocused, !view.isFirstResponder {
                    view.becomeFirstResponder()
                }
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: OrbitMobilePromptTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let height = uiView.measuredHeight(forWidth: width)
        return CGSize(width: width, height: height)
    }

    // MARK: - Types

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate, UITextDropDelegate {
        var parent: OrbitMobilePromptEditor

        init(parent: OrbitMobilePromptEditor) { self.parent = parent }

        func textViewDidChange(_ textView: UITextView) {
            guard let promptView = textView as? OrbitMobilePromptTextView else { return }
            promptView.updatePlaceholderVisibility()
            let next = textView.text ?? ""
            if parent.text != next { parent.text = next }
            promptView.invalidateIntrinsicContentSize()
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            if !parent.isFocused { parent.isFocused = true }
            parent.onFocusTap?()
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            if parent.isFocused { parent.isFocused = false }
        }

        func textView(
            _ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText replacement: String
        ) -> Bool {
            if replacement == "\n", textView.markedTextRange == nil {
                // Only software Return inserts a newline unless hardware key command took over; on iPhone/iPad Return
                // in the composer submits via keyCommand on hardware keyboards and behaves natively on touch.
                return true
            }
            return true
        }

        func textDroppableView(
            _ textDroppableView: UIView & UITextDroppable, proposalForDrop drop: any UITextDropRequest
        ) -> UITextDropProposal {
            let providers = drop.dropSession.items.map(\.itemProvider)
            guard OrbitMobileAskAttachmentImporter.shouldImportAsAttachments(providers, forPaste: false) else {
                return drop.suggestedProposal
            }
            // Own image and file drops so UIKit doesn't also insert an inline attachment into the text.
            let proposal = UITextDropProposal(operation: .copy)
            proposal.dropAction = .insert
            proposal.dropPerformer = .delegate
            return proposal
        }

        func textDroppableView(
            _ textDroppableView: UIView & UITextDroppable, willPerformDrop drop: any UITextDropRequest
        ) {
            let providers = drop.dropSession.items.map(\.itemProvider)
            guard OrbitMobileAskAttachmentImporter.shouldImportAsAttachments(providers, forPaste: false) else { return }
            parent.onImportProviders(providers)
        }

        func textDroppableView(
            _ textDroppableView: UIView & UITextDroppable,
            previewForDroppingAllItemsWithDefault defaultPreview: UITargetedDragPreview
        ) -> UITargetedDragPreview? {
            defaultPreview
        }
    }
}

/// Custom `UITextView` handling placeholder display, hardware shortcuts, image paste, and line-capped height.
final class OrbitMobilePromptTextView: UITextView {
    // MARK: - Variables

    var maxLines: Int = 6
    var onPasteProviders: (([NSItemProvider]) -> Void)?
    var onSubmit: ((_ isAlternate: Bool) -> Void)?
    var onMoveSelection: ((_ delta: Int) -> Bool)?
    var onEscape: (() -> Bool)?
    var onStop: (() -> Bool)?

    private let placeholderLabel = UILabel()

    // MARK: - Initializers

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        placeholderLabel.font = .preferredFont(forTextStyle: .body)
        placeholderLabel.adjustsFontForContentSizeCategory = true
        placeholderLabel.numberOfLines = 1
        placeholderLabel.lineBreakMode = .byTruncatingTail
        placeholderLabel.isUserInteractionEnabled = false
        placeholderLabel.isAccessibilityElement = false
        addSubview(placeholderLabel)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: Self, _) in
            self.setNeedsLayout()
            self.invalidateIntrinsicContentSize()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // MARK: - Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        let origin = CGPoint(x: textContainerInset.left, y: textContainerInset.top)
        let width = max(0, bounds.width - textContainerInset.left - textContainerInset.right)
        let fitting = placeholderLabel.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        placeholderLabel.frame = CGRect(origin: origin, size: CGSize(width: width, height: fitting.height))
    }

    func setPlaceholder(_ text: String, color: UIColor) {
        if placeholderLabel.text != text {
            placeholderLabel.text = text
            setNeedsLayout()
        }
        placeholderLabel.textColor = color
        updatePlaceholderVisibility()
    }

    func updatePlaceholderVisibility() {
        placeholderLabel.isHidden = !(text ?? "").isEmpty
    }

    func measuredHeight(forWidth width: CGFloat) -> CGFloat {
        let activeFont = font ?? .preferredFont(forTextStyle: .body)
        let lineHeight = activeFont.lineHeight
        let minHeight = ceil(lineHeight)
        let maxHeight = ceil(lineHeight * CGFloat(max(1, maxLines)))
        let fitting = sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let clamped = min(maxHeight, max(minHeight, ceil(fitting)))
        isScrollEnabled = fitting > maxHeight + 1
        return clamped
    }

    // MARK: - Keyboard Commands

    override var keyCommands: [UIKeyCommand]? {
        var commands = super.keyCommands ?? []
        guard isEditable, markedTextRange == nil else { return commands }
        func add(_ input: String, _ modifiers: UIKeyModifierFlags, _ action: Selector, _ title: String? = nil) {
            let cmd = UIKeyCommand(input: input, modifierFlags: modifiers, action: action)
            cmd.discoverabilityTitle = title
            cmd.wantsPriorityOverSystemBehavior = true
            commands.append(cmd)
        }
        add("\r", [], #selector(handleReturn), String(localized: "Send"))
        add("\r", .command, #selector(handleAlternateReturn), String(localized: "Alternate Send"))
        add("\r", .shift, #selector(handleNewline), String(localized: "New Line"))
        add(UIKeyCommand.inputUpArrow, [], #selector(handleUpArrow))
        add(UIKeyCommand.inputDownArrow, [], #selector(handleDownArrow))
        add(UIKeyCommand.inputEscape, [], #selector(handleEscape))
        add(".", .command, #selector(handleStop), String(localized: "Stop"))
        return commands
    }

    @objc private func handleReturn() {
        guard isEditable, markedTextRange == nil else { return }
        onSubmit?(false)
    }

    @objc private func handleAlternateReturn() {
        guard isEditable, markedTextRange == nil else { return }
        onSubmit?(true)
    }

    @objc private func handleNewline() {
        guard isEditable, markedTextRange == nil else { return }
        insertText("\n")
    }

    @objc private func handleUpArrow() {
        guard onMoveSelection?(-1) != true else { return }
        moveCursor(by: -1)
    }

    @objc private func handleDownArrow() {
        guard onMoveSelection?(1) != true else { return }
        moveCursor(by: 1)
    }

    @objc private func handleEscape() {
        _ = onEscape?()
    }

    @objc private func handleStop() {
        _ = onStop?()
    }

    private func moveCursor(by delta: Int) {
        let direction: UITextDirection =
            delta < 0 ? UITextDirection.storage(.backward) : UITextDirection.storage(.forward)
        guard let selected = selectedTextRange,
            let next = tokenizer.position(
                from: delta < 0 ? selected.start : selected.end, toBoundary: .line, inDirection: direction)
        else { return }
        selectedTextRange = textRange(from: next, to: next)
    }

    // MARK: - Paste

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)), isEditable, UIPasteboard.general.hasImages {
            // Checking `hasImages` reads pasteboard metadata only and avoids triggering iOS's paste notice.
            return true
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override func canPaste(_ itemProviders: [NSItemProvider]) -> Bool {
        guard isEditable else { return false }
        if OrbitMobileAskAttachmentImporter.shouldImportAsAttachments(itemProviders, forPaste: false) {
            return true
        }
        return super.canPaste(itemProviders)
    }

    override func paste(itemProviders: [NSItemProvider]) {
        guard isEditable else { return }
        if OrbitMobileAskAttachmentImporter.shouldImportAsAttachments(itemProviders, forPaste: false) {
            onPasteProviders?(itemProviders)
            return
        }
        super.paste(itemProviders: itemProviders)
    }

    override func paste(_ sender: Any?) {
        guard isEditable else { return }
        let board = UIPasteboard.general
        let providers = board.itemProviders
        if OrbitMobileAskAttachmentImporter.shouldImportAsAttachments(providers, forPaste: true) {
            onPasteProviders?(providers)
            return
        }
        if board.hasImages, !board.hasStrings, let images = board.images, !images.isEmpty {
            let imageProviders = images.map { NSItemProvider(object: $0) }
            onPasteProviders?(imageProviders)
            return
        }
        super.paste(sender)
    }
}
