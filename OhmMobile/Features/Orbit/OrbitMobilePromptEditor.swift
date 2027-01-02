import OhmCore
import SwiftUI
import UIKit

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

/// Downward pan over the composer dismisses the keyboard without triggering pills underneath.
struct OrbitMobileKeyboardDismissPan: UIGestureRecognizerRepresentable {
    // MARK: - Variables

    let isEnabled: Bool

    // MARK: - Actions

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.cancelsTouchesInView = true
        recognizer.isEnabled = isEnabled
        recognizer.delegate = context.coordinator
        context.coordinator.isEnabled = isEnabled
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        recognizer.isEnabled = isEnabled
        context.coordinator.isEnabled = isEnabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        if recognizer.state == .began {
            UIApplication.shared.dismissKeyboard()
        }
    }

    // MARK: - Types

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isEnabled = false

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard isEnabled, let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view else {
                return false
            }
            var touched = view.hitTest(pan.location(in: view), with: nil)
            while let current = touched {
                if let textView = current as? UITextView, textView.isScrollEnabled,
                    textView.contentOffset.y > -textView.adjustedContentInset.top + 1
                {
                    return false
                }
                touched = current.superview
            }
            let velocity = pan.velocity(in: view)
            return velocity.y > 0 && abs(velocity.y) > abs(velocity.x) * 1.3
        }
    }
}

/// Steps back as a finger comes in from the leading edge, as in Messages. Code scrolled sideways under it goes first.
struct VersoEdgeSwipe: ViewModifier {
    // MARK: - Variables

    var isOn = true
    var progress: Binding<CGFloat>? = nil
    let back: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var offset: CGFloat = 0
    @State private var width: CGFloat = 0
    @State private var dismissedKeyboard = false
    @State private var completionToken = 0

    // MARK: - Body

    func body(content: Content) -> some View {
        let isLeftToRight = layoutDirection == .leftToRight
        let shadowColor = Color.black.opacity(colorScheme == .dark ? 0.38 : 0.14)
        content
            .background(OrbitMobileAskConversation.ground.ignoresSafeArea())
            .shadow(color: shadowColor, radius: 14, x: isLeftToRight ? -4 : 4, y: 0)
            .offset(x: reduceMotion ? 0 : isLeftToRight ? offset : -offset)
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
            .gesture(
                OrbitMobileEdgePan(
                    isOn: isOn, isLeftToRight: isLeftToRight, onMove: move, onEnd: end))
    }

    // MARK: - Actions

    private func move(_ translation: CGFloat) {
        completionToken &+= 1
        let clamped = max(0, min(width > 0 ? width : translation, translation))
        if clamped > 4, !dismissedKeyboard {
            dismissedKeyboard = true
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        offset = clamped
        progress?.wrappedValue = width > 0 ? clamped / width : 0
    }

    private func end(at speed: CGFloat) {
        dismissedKeyboard = false
        guard width > 0 else {
            offset = 0
            progress?.wrappedValue = 0
            return
        }
        let goesBack = offset > 24 && (offset + speed * 0.25 > width * 0.45)
        if reduceMotion {
            offset = 0
            progress?.wrappedValue = 0
            if goesBack { back() }
            return
        }
        completionToken &+= 1
        let token = completionToken
        withAnimation(.spring(duration: 0.26, bounce: 0)) {
            offset = goesBack ? width : 0
            progress?.wrappedValue = goesBack ? 1 : 0
        } completion: {
            guard token == completionToken, goesBack else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                progress?.wrappedValue = 0
                back()
            }
        }
    }
}

/// A finger that comes in from the view's leading edge, which in an open book isn't the screen's, in points and points a
/// second away from it.
private struct OrbitMobileEdgePan: UIGestureRecognizerRepresentable {
    // MARK: - Variables

    let isOn: Bool
    let isLeftToRight: Bool
    let onMove: (CGFloat) -> Void
    let onEnd: (CGFloat) -> Void

    private var direction: CGFloat { isLeftToRight ? 1 : -1 }

    // MARK: - Actions

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = context.coordinator
        recognizer.isEnabled = isOn
        context.coordinator.isLeftToRight = isLeftToRight
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        recognizer.isEnabled = isOn
        context.coordinator.isLeftToRight = isLeftToRight
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began, .changed: onMove(recognizer.translation(in: recognizer.view?.window).x * direction)
        case .ended: onEnd(recognizer.velocity(in: recognizer.view?.window).x * direction)
        case .cancelled, .failed: onEnd(-.infinity)
        default: break
        }
    }

    // MARK: - Types

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private static let reach: CGFloat = 28
        var isLeftToRight = true

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let view = recognizer.view else { return false }
            let place = touch.location(in: view).x
            guard (isLeftToRight ? place : view.bounds.width - place) <= Self.reach else { return false }
            var touched = touch.view
            while let current = touched {
                if let scroll = current as? UIScrollView, scroll.contentSize.width > scroll.bounds.width + 1 {
                    let start = -scroll.adjustedContentInset.left
                    let end = scroll.contentSize.width + scroll.adjustedContentInset.right - scroll.bounds.width
                    let offset = scroll.contentOffset.x
                    guard isLeftToRight ? offset <= start + 1 : offset >= end - 1 else { return false }
                }
                touched = current.superview
            }
            return true
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let speed = pan.velocity(in: pan.view)
            return speed.x * (isLeftToRight ? 1 : -1) > abs(speed.y)
        }

        /// A drag that starts at the edge is the way back before it scrolls anything.
        func gestureRecognizer(
            _ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer
        ) -> Bool { other.view is UIScrollView }
    }
}
