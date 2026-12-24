import AppKit
import SwiftUI

// MARK: - Native Ask Composer Text View

/// Native AppKit `NSTextView` backing the Ask composer with exact keyboard semantics:
/// - `Return` sends (or queues when running); `⌘Return` steers immediately.
/// - `⇧Return` / `⌥Return` inserts a newline natively.
/// - `Esc` dismisses open suggestions, stops a running turn when empty, closes the Side drawer, or unfocuses while keeping the draft intact.
/// - Arrows, Tab and Backspace go to the composer first, which moves through suggestions, chips and earlier prompts.
struct OrbitAskComposerTextView: NSViewRepresentable {
    // MARK: - Types

    /// A key the composer may take before the text does, pressed without modifiers and with nothing selected.
    enum Key: UInt16 {
        case left = 123
        case right = 124
        case down = 125
        case up = 126
        case delete = 51
        case tab = 48
    }

    struct Ghost: Equatable {
        /// The text it belongs to. While the field has any other, there is nothing to say.
        let text: String
        let words: String
        var takesTab = false
    }

    // MARK: - Variables

    @Binding var text: String
    /// Where the insertion point is, in UTF-16 units.
    @Binding var caret: Int
    /// Gray words after the text: what to type, or what the agent suggests, which Tab takes.
    let ghost: Ghost
    let fontSize: CGFloat
    let focusRequest: Int
    @Binding var isFocused: Bool
    var isVisible: Bool = true
    var minHeight: CGFloat = 20
    var maxHeight: CGFloat = 108
    /// `true` when `⌘Return` requests immediate steer/redirect; `false` for plain `Return`.
    let onSubmit: (Bool) -> Void
    /// Returns `true` when `⌃Return` or `⌘⇧Return` sent the first queued follow-up immediately.
    var onSendQueued: () -> Bool = { false }
    /// Returns `true` when Escape was consumed.
    let onEscape: () -> Bool
    /// Returns `true` when the composer took the key.
    let onKey: (Key) -> Bool
    /// Returns `true` when paste attached files or images; `false` falls through to AppKit paste.
    var onPaste: (() -> Bool)? = nil

    // MARK: - NSViewRepresentable

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay

        let textView = OrbitAskComposerNSTextView()
        textView.delegate = context.coordinator
        textView.drawsBackground = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isEditable = true
        textView.isSelectable = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.minSize = NSSize(width: 0, height: minHeight)
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 0, height: 1)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.font = .systemFont(ofSize: fontSize)
        textView.textColor = .labelColor
        textView.insertionPointColor = .labelColor
        textView.string = text
        textView.ghost = ghost
        textView.isVisible = isVisible
        textView.coordinator = context.coordinator

        scrollView.documentView = textView
        context.coordinator.textView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? OrbitAskComposerNSTextView else { return }

        textView.isVisible = isVisible
        textView.minSize = NSSize(width: 0, height: minHeight)
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)

        textView.ghost = ghost
        let targetFont = NSFont.systemFont(ofSize: fontSize)
        if textView.font != targetFont {
            textView.font = targetFont
        }
        if !textView.hasMarkedText(), textView.string != text {
            context.coordinator.isApplyingProgrammatic = true
            let clamped = min(caret, text.utf16.count)
            textView.string = text
            textView.setSelectedRange(NSRange(location: clamped, length: 0))
            textView.undoManager?.removeAllActions(withTarget: textView)
            context.coordinator.isApplyingProgrammatic = false
            textView.needsDisplay = true
            textView.invalidateIntrinsicContentSize()
            textView.scrollRangeToVisible(textView.selectedRange())
        }

        if !isVisible {
            textView.cancelPendingFocus()
            context.coordinator.lastFocusRequest = focusRequest
            if let window = textView.window, window.firstResponder === textView {
                window.makeFirstResponder(nil)
            }
        } else if context.coordinator.lastFocusRequest != focusRequest {
            context.coordinator.lastFocusRequest = focusRequest
            textView.requestFocus()
        } else if !isFocused, let window = textView.window, window.firstResponder === textView {
            window.makeFirstResponder(nil)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let textView = nsView.documentView as? OrbitAskComposerNSTextView,
            let container = textView.textContainer,
            let layoutManager = textView.layoutManager
        else { return nil }
        let width = proposal.width ?? nsView.bounds.width
        guard width > 0 else { return CGSize(width: 1, height: minHeight) }
        if abs(container.containerSize.width - width) > 0.5 {
            container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        }
        layoutManager.ensureLayout(for: container)
        let lineHeight = layoutManager.defaultLineHeight(for: textView.font ?? .systemFont(ofSize: fontSize))
        let used = layoutManager.usedRect(for: container).height + textView.textContainerInset.height * 2
        let rawHeight = max(lineHeight + textView.textContainerInset.height * 2, used)
        let clamped = min(maxHeight, max(minHeight, ceil(rawHeight)))
        let needsScroll = rawHeight > maxHeight + 1
        if nsView.hasVerticalScroller != needsScroll {
            nsView.hasVerticalScroller = needsScroll
            if needsScroll {
                textView.scrollRangeToVisible(textView.selectedRange())
            }
        }
        return CGSize(width: width, height: clamped)
    }

    // MARK: - Types

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: OrbitAskComposerTextView
        weak var textView: OrbitAskComposerNSTextView?
        var lastFocusRequest: Int
        var isApplyingProgrammatic = false

        init(parent: OrbitAskComposerTextView) {
            self.parent = parent
            self.lastFocusRequest = parent.focusRequest
        }

        func textDidChange(_ notification: Notification) {
            guard !isApplyingProgrammatic, let textView else { return }
            let value = textView.string
            if parent.text != value {
                parent.text = value
            }
            textView.needsDisplay = true
            textView.invalidateIntrinsicContentSize()
            textView.scrollRangeToVisible(textView.selectedRange())
        }

        func textDidBeginEditing(_ notification: Notification) {
            if !parent.isFocused { parent.isFocused = true }
        }

        func textDidEndEditing(_ notification: Notification) {
            if parent.isFocused { parent.isFocused = false }
        }

        func syncLiveText() {
            guard let textView else { return }
            let value = textView.string
            if parent.text != value {
                parent.text = value
            }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isApplyingProgrammatic, let textView else { return }
            let location = textView.selectedRange().location
            if parent.caret != location { parent.caret = location }
        }
    }
}

@MainActor
final class OrbitAskComposerNSTextView: NSTextView {
    private static let returnKeyCodes: Set<UInt16> = [36, 76]
    private static let escapeKeyCode: UInt16 = 53

    weak var coordinator: OrbitAskComposerTextView.Coordinator?
    var ghost: OrbitAskComposerTextView.Ghost? {
        didSet {
            guard ghost != oldValue else { return }
            setAccessibilityPlaceholderValue(ghost?.words)
            needsDisplay = true
        }
    }
    var isVisible: Bool = true
    private var pendingFocus = false
    private var focusGeneration: UInt64 = 0

    func requestFocus() {
        guard isVisible else {
            cancelPendingFocus()
            return
        }
        pendingFocus = true
        applyFocusIfInWindow()
    }

    func cancelPendingFocus() {
        pendingFocus = false
        focusGeneration &+= 1
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            focusGeneration &+= 1
        } else if isVisible && pendingFocus {
            applyFocusIfInWindow()
        }
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became, let coordinator, !coordinator.parent.isFocused {
            coordinator.parent.isFocused = true
        }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned, let coordinator, coordinator.parent.isFocused {
            coordinator.parent.isFocused = false
        }
        return resigned
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let ghost, string == ghost.text, !hasMarkedText(), let textContainer, let layoutManager else { return }
        var origin = NSPoint(
            x: textContainerInset.width + textContainer.lineFragmentPadding, y: textContainerInset.height)
        if !string.isEmpty {
            let last = NSRange(location: layoutManager.numberOfGlyphs - 1, length: 1)
            let end = layoutManager.boundingRect(forGlyphRange: last, in: textContainer)
            origin = NSPoint(x: origin.x + end.maxX, y: origin.y + end.minY)
        }
        let font = font ?? NSFont.systemFont(ofSize: 13.5)
        let words = NSMutableAttributedString(
            string: ghost.words, attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor])
        if ghost.takesTab {
            words.append(
                NSAttributedString(
                    string: "  ⇥", attributes: [.font: font, .foregroundColor: NSColor.tertiaryLabelColor]))
        }
        words.draw(
            with: NSRect(x: origin.x, y: origin.y, width: bounds.width - origin.x, height: bounds.height - origin.y),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    override func paste(_ sender: Any?) {
        if coordinator?.parent.onPaste?() == true { return }
        super.paste(sender)
    }

    override func cancelOperation(_ sender: Any?) {
        guard !hasMarkedText(), let coordinator else { return }
        coordinator.syncLiveText()
        _ = coordinator.parent.onEscape()
    }

    override func keyDown(with event: NSEvent) {
        guard !hasMarkedText(), let coordinator else {
            super.keyDown(with: event)
            return
        }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])

        if Self.returnKeyCodes.contains(event.keyCode) {
            if modifiers.isEmpty {
                coordinator.syncLiveText()
                coordinator.parent.onSubmit(false)
                return
            }
            if modifiers == [.command] {
                coordinator.syncLiveText()
                coordinator.parent.onSubmit(true)
                return
            }
            if modifiers == [.control] || modifiers == [.command, .shift] {
                if coordinator.parent.onSendQueued() { return }
            }
            super.keyDown(with: event)
            return
        }

        if event.keyCode == Self.escapeKeyCode, modifiers.isEmpty {
            coordinator.syncLiveText()
            _ = coordinator.parent.onEscape()
            return
        }

        if modifiers.isEmpty, selectedRange().length == 0,
            let key = OrbitAskComposerTextView.Key(rawValue: event.keyCode)
        {
            coordinator.syncLiveText()
            if coordinator.parent.onKey(key) { return }
        }

        super.keyDown(with: event)
    }

    private func applyFocusIfInWindow() {
        guard isVisible, let window else {
            if !isVisible { cancelPendingFocus() }
            return
        }
        pendingFocus = false
        focusGeneration &+= 1
        let generation = focusGeneration
        window.makeFirstResponder(self)
        setSelectedRange(NSRange(location: string.utf16.count, length: 0))
        DispatchQueue.main.async { [weak self] in
            guard let self,
                self.focusGeneration == generation,
                self.isVisible,
                let win = self.window,
                win.isKeyWindow
            else { return }
            if win.firstResponder !== self {
                win.makeFirstResponder(self)
                self.setSelectedRange(NSRange(location: self.string.utf16.count, length: 0))
            }
        }
    }
}

/// Host switcher shown when paired Macs are available via Device Link.
struct OrbitAskHostMenu: View {
    // MARK: - Variables

    let ask: AskSessionStore
    let selectedHostID: UUID?
    let onSelect: (UUID?) -> Void

    private var selectedHost: BrowserAskHost? {
        ask.hosts.first { $0.id == selectedHostID } ?? ask.hosts.first
    }

    // MARK: - Body

    var body: some View {
        Menu {
            Section("Run on") {
                ForEach(ask.hosts) { candidate in
                    Button {
                        onSelect(candidate.id)
                    } label: {
                        Label(
                            candidate.isLocal
                                ? candidate.name : "\(candidate.name)\(candidate.isReachable ? "" : " (Offline)")",
                            systemImage: candidate.id == selectedHost?.id ? "checkmark" : candidate.symbol
                        )
                    }
                    .disabled(!candidate.isReachable && candidate.id != selectedHost?.id)
                }
            }
            .labelStyle(.titleAndIcon)
        } label: {
            Label(
                selectedHost?.name ?? String(localized: "This Mac"),
                systemImage: selectedHost?.symbol ?? "desktopcomputer"
            )
            .labelStyle(.titleAndIcon)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .fixedSize()
        .help("Switch Mac")
    }
}
