import AppKit
import QuickLookUI
import SwiftUI

// MARK: - Native Ask Composer Text View

/// Native `NSTextView` for the Ask composer: Return sends/queues, Cmd+Return steers, Shift/Option+Return adds a newline,
/// Esc dismisses/stops/closes/unfocuses, and arrows/Tab/Backspace route to the composer first.
struct OrbitAskComposerTextView: NSViewRepresentable {
    // MARK: - Types

    /// An unmodified key the composer may consume before the text view when nothing is selected.
    enum Key: UInt16 {
        case left = 123
        case right = 124
        case down = 125
        case up = 126
        case delete = 51
        case tab = 48
    }

    struct Ghost: Equatable {
        /// The text it belongs to; hidden whenever the field holds anything else.
        let text: String
        let words: String
        var takesTab = false
    }

    // MARK: - Variables

    let composerID: AnyHashable
    @Binding var text: String
    /// Insertion point offset in UTF-16 units.
    @Binding var caret: Int
    /// Gray suffix after `text`; Tab accepts when `takesTab` is true.
    let ghost: Ghost
    let fontSize: CGFloat
    let focusRequest: Int
    @Binding var isFocused: Bool
    var isVisible = true
    var minHeight: CGFloat = 20
    var maxHeight: CGFloat = 108
    /// `true` for immediate steer/redirect (`Cmd+Return`), `false` for plain `Return`.
    let onSubmit: (Bool) -> Void
    /// Returns `true` when `Ctrl+Return` or `Cmd+Shift+Return` sent the first queued follow-up.
    var onSendQueued: () -> Bool = { false }
    let onEscape: () -> Bool
    let onKey: (Key) -> Bool
    var onPaste: (() -> Bool)?

    // MARK: - NSViewRepresentable

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        let textView = OrbitAskComposerNSTextView()
        textView.delegate = context.coordinator
        textView.coordinator = context.coordinator
        textView.drawsBackground = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 0, height: 1)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.textColor = .labelColor
        textView.insertionPointColor = .labelColor
        scrollView.documentView = textView
        context.coordinator.textView = textView
        updateNSView(scrollView, context: context)
        return scrollView
    }
    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? OrbitAskComposerNSTextView else {
            context.coordinator.parent = self
            context.coordinator.lastComposerID = composerID
            return
        }
        if context.coordinator.lastComposerID != composerID {
            if textView.hasMarkedText() {
                textView.unmarkText()
                context.coordinator.syncLiveText()
            }
            context.coordinator.lastComposerID = composerID
        }
        context.coordinator.parent = self
        context.coordinator.isInUpdate = true
        defer { context.coordinator.isInUpdate = false }
        textView.isVisible = isVisible
        textView.minSize = NSSize(width: 0, height: minHeight)
        textView.ghost = ghost
        let targetFont = NSFont.systemFont(ofSize: fontSize)
        if textView.font != targetFont {
            textView.font = targetFont
            textView.refreshLayout()
        }
        if !textView.hasMarkedText(), textView.string != text {
            context.coordinator.isApplyingProgrammatic = true
            textView.string = text
            textView.setSelectedRange(NSRange(location: min(caret, text.utf16.count), length: 0))
            textView.undoManager?.removeAllActions(withTarget: textView)
            context.coordinator.isApplyingProgrammatic = false
            textView.refreshLayout()
        }
        if !isVisible {
            textView.cancelPendingFocus()
            context.coordinator.lastFocusRequest = focusRequest
        } else if context.coordinator.lastFocusRequest != focusRequest {
            context.coordinator.lastFocusRequest = focusRequest
            textView.requestFocus()
        }
        if !isVisible || !isFocused, let window = textView.window, window.firstResponder === textView {
            window.makeFirstResponder(nil)
        }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let textView = nsView.documentView as? OrbitAskComposerNSTextView else { return nil }
        let width = proposal.width ?? nsView.bounds.width
        guard width > 0, width.isFinite else { return CGSize(width: 1, height: minHeight) }
        guard let rawHeight = textView.measuredHeight(at: width) else { return nil }
        let needsScroll = rawHeight > maxHeight + 1
        if nsView.hasVerticalScroller != needsScroll {
            nsView.hasVerticalScroller = needsScroll
            if needsScroll { textView.revealCaretIfNeeded() }
        }
        return CGSize(width: width, height: min(maxHeight, max(minHeight, ceil(rawHeight))))
    }

    // MARK: - Types

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: OrbitAskComposerTextView
        weak var textView: OrbitAskComposerNSTextView?
        var lastComposerID: AnyHashable
        var lastFocusRequest: Int
        var isApplyingProgrammatic = false
        var isInUpdate = false
        init(parent: OrbitAskComposerTextView) {
            self.parent = parent
            self.lastComposerID = parent.composerID
            // Only a visible editor that already wants focus replays it on attachment.
            self.lastFocusRequest =
                parent.isVisible && parent.isFocused ? parent.focusRequest &- 1 : parent.focusRequest
        }
        func textDidChange(_ notification: Notification) {
            guard !isApplyingProgrammatic, let textView else { return }
            syncLiveText()
            textView.refreshLayout()
        }
        func syncLiveText() {
            guard let textView else { return }
            let value = textView.string
            if parent.text != value { parent.text = value }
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
    // MARK: - Static Variables

    private static let returnKeyCodes: Set<UInt16> = [36, 76]
    private static let escapeKeyCode: UInt16 = 53
    private static let attachmentPasteboardTypes: [NSPasteboard.PasteboardType] = {
        var types: [NSPasteboard.PasteboardType] = [
            .fileURL, .png, .tiff,
            NSPasteboard.PasteboardType("public.image"),
            NSPasteboard.PasteboardType("com.apple.is-remote-clipboard"),
        ]
        for raw in NSImage.imageTypes {
            let type = NSPasteboard.PasteboardType(rawValue: raw)
            if !types.contains(type) { types.append(type) }
        }
        return types
    }()
    /// Gray, and still read easily on glass, where the system's own secondary label is too faint.
    private static let ghostColor = NSColor(name: nil) {
        $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.65) : NSColor(white: 0, alpha: 0.62)
    }
    // MARK: - Variables

    weak var coordinator: OrbitAskComposerTextView.Coordinator?
    var ghost: OrbitAskComposerTextView.Ghost? {
        didSet {
            guard ghost != oldValue else { return }
            setAccessibilityPlaceholderValue(ghost?.words)
            needsDisplay = true
        }
    }
    var isVisible = true
    private var pendingFocusGeneration: UInt64?
    private var focusGeneration: UInt64 = 0

    /// Measurements belong to the current text and font revision only.
    private var heights: [CGFloat: CGFloat] = [:]

    // MARK: - Actions - Layout

    func measuredHeight(at width: CGFloat) -> CGFloat? {
        if let height = heights[width] { return height }
        guard let textContainer, let layoutManager, let font else { return nil }
        if textContainer.containerSize.width != width {
            textContainer.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        }
        layoutManager.ensureLayout(for: textContainer)
        let height =
            max(layoutManager.defaultLineHeight(for: font), layoutManager.usedRect(for: textContainer).height)
            + textContainerInset.height * 2
        if heights.count >= 4 { heights.removeAll(keepingCapacity: true) }
        heights[width] = height
        return height
    }

    func refreshLayout() {
        heights.removeAll(keepingCapacity: true)
        needsDisplay = true
        invalidateIntrinsicContentSize()
        if enclosingScrollView?.hasVerticalScroller == true { revealCaretIfNeeded() }
    }

    func revealCaretIfNeeded() {
        let caret = selectedRange()
        guard isVisible, !hasMarkedText(), caret.length == 0, caret.location != NSNotFound,
            !visibleRect.isEmpty, let layoutManager, let textStorage, caret.location <= textStorage.length
        else { return }
        let line: NSRect
        if caret.location == textStorage.length, layoutManager.extraLineFragmentTextContainer != nil {
            line = layoutManager.extraLineFragmentRect
        } else {
            guard textStorage.length > 0 else { return }
            let index = min(caret.location, textStorage.length - 1)
            let glyph = layoutManager.glyphIndexForCharacter(at: index)
            line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        }
        let top = line.minY + textContainerOrigin.y
        if top < visibleRect.minY || top + line.height > visibleRect.maxY { scrollRangeToVisible(caret) }
    }

    // MARK: - Actions - Focus and input

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { false }

    func requestFocus() {
        guard isVisible else { return cancelPendingFocus() }
        focusGeneration &+= 1
        pendingFocusGeneration = focusGeneration
        applyPendingFocus()
    }
    func cancelPendingFocus() {
        focusGeneration &+= 1
        pendingFocusGeneration = nil
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else {
            focusGeneration &+= 1
            return
        }
        if isVisible { applyPendingFocus() }
    }
    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became, let coordinator, !coordinator.parent.isFocused {
            updateFocusBinding(true, coordinator: coordinator)
        }
        return became
    }
    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned, let coordinator, coordinator.parent.isFocused {
            updateFocusBinding(false, coordinator: coordinator)
        }
        return resigned
    }
    private func updateFocusBinding(_ focused: Bool, coordinator: OrbitAskComposerTextView.Coordinator) {
        if coordinator.isInUpdate {
            DispatchQueue.main.async { [weak coordinator] in
                guard let coordinator, coordinator.parent.isFocused != focused else { return }
                coordinator.parent.isFocused = focused
            }
        } else {
            coordinator.parent.isFocused = focused
        }
    }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let ghost, string == ghost.text, !hasMarkedText(), let textContainer, let layoutManager else { return }
        var origin = NSPoint(
            x: textContainerInset.width + textContainer.lineFragmentPadding, y: textContainerInset.height)
        if !string.isEmpty, layoutManager.numberOfGlyphs > 0 {
            let end = layoutManager.boundingRect(
                forGlyphRange: NSRange(location: layoutManager.numberOfGlyphs - 1, length: 1), in: textContainer)
            origin = NSPoint(x: origin.x + end.maxX, y: origin.y + end.minY)
        }
        let drawWidth = max(0, bounds.width - origin.x)
        let drawHeight = max(0, bounds.height - origin.y)
        guard drawWidth > 0, drawHeight > 0 else { return }
        let font = font ?? .systemFont(ofSize: 14)
        let words = NSMutableAttributedString(
            string: ghost.words, attributes: [.font: font, .foregroundColor: Self.ghostColor])
        if ghost.takesTab {
            let tab = NSAttributedString(
                string: "  ⇥", attributes: [.font: font, .foregroundColor: NSColor.tertiaryLabelColor])
            words.append(tab)
        }
        words.draw(
            with: NSRect(x: origin.x, y: origin.y, width: drawWidth, height: drawHeight),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        var types = super.readablePasteboardTypes
        for type in Self.attachmentPasteboardTypes where !types.contains(type) { types.append(type) }
        return types
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)), isEditable,
            NSPasteboard.general.availableType(from: readablePasteboardTypes) != nil
        {
            return true
        }
        return super.validateUserInterfaceItem(item)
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
            if modifiers.isEmpty || modifiers == [.command] {
                coordinator.syncLiveText()
                coordinator.parent.onSubmit(modifiers == [.command])
                return
            }
            if modifiers == [.control] || modifiers == [.command, .shift], coordinator.parent.onSendQueued() { return }
        } else if event.keyCode == Self.escapeKeyCode, modifiers.isEmpty {
            coordinator.syncLiveText()
            _ = coordinator.parent.onEscape()
            return
        } else if modifiers.isEmpty, selectedRange().length == 0,
            let key = OrbitAskComposerTextView.Key(rawValue: event.keyCode)
        {
            coordinator.syncLiveText()
            if coordinator.parent.onKey(key) { return }
        }
        super.keyDown(with: event)
    }
    private func applyPendingFocus() {
        guard isVisible, let generation = pendingFocusGeneration, generation == focusGeneration, let window else {
            if !isVisible { cancelPendingFocus() }
            return
        }
        pendingFocusGeneration = nil
        if window.firstResponder !== self {
            window.makeFirstResponder(self)
        }
    }
}

/// Host switcher shown when paired Macs are available via Device Link.
struct OrbitAskHostMenu: View {
    // MARK: - Variables

    let ask: AskSessionStore
    let selectedHostID: UUID?
    let onSelect: (UUID?) -> Void
    private var selectedHost: BrowserAskHost? { ask.hosts.first { $0.id == selectedHostID } ?? ask.hosts.first }

    // MARK: - Body

    var body: some View {
        Menu {
            Section("Run on") {
                ForEach(ask.hosts) { candidate in
                    let isSelected = candidate.id == selectedHost?.id
                    let title =
                        candidate.isLocal || candidate.isReachable ? candidate.name : "\(candidate.name) (Offline)"
                    Button {
                        onSelect(candidate.id)
                    } label: {
                        Label(title, systemImage: isSelected ? "checkmark" : candidate.symbol)
                    }
                    .disabled(!candidate.isReachable && !isSelected)
                }
            }
            .labelStyle(.titleAndIcon)
            ForEach(ask.hosts.filter { !$0.isLocal && $0.isReachable }) { mac in
                if let id = mac.id {
                    Section(mac.name) { OrbitViewScreenButton(macID: id, macName: mac.name) }
                        .labelStyle(.titleAndIcon)
                }
            }
        } label: {
            Label(
                selectedHost?.name ?? String(localized: "This Mac"),
                systemImage: selectedHost?.symbol ?? "desktopcomputer"
            )
            .labelStyle(.titleAndIcon)
        }
        .menuStyle(.button).buttonStyle(.borderless).fixedSize().help("Switch Mac")
    }
}
