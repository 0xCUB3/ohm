import AppKit
import SwiftUI

// MARK: - Native Ask Composer Text View

/// Native AppKit `NSTextView` backing the Ask composer with exact keyboard semantics:
/// - `Return` sends (or queues when running); `⌘Return` steers immediately.
/// - `⇧Return` / `⌥Return` inserts a newline natively.
/// - `Esc` dismisses open suggestions, stops a running turn when empty, closes the Side drawer, or unfocuses while keeping the draft intact.
/// - `Up Arrow` at position 0 on an empty draft recalls the last user prompt.
struct OrbitAskComposerTextView: NSViewRepresentable {
    // MARK: - Variables

    @Binding var text: String
    let placeholder: String
    let fontSize: CGFloat
    let focusRequest: Int
    @Binding var isFocused: Bool
    var isVisible: Bool = true
    var minHeight: CGFloat = 20
    var maxHeight: CGFloat = 108
    /// `true` when `⌘Return` requests immediate steer/redirect; `false` for plain `Return`.
    let onSubmit: (Bool) -> Void
    /// Returns `true` when Escape was consumed.
    let onEscape: () -> Bool
    /// Returns `true` when Up Arrow was consumed (hybrid omnibox navigation).
    var onMoveUp: (() -> Bool)? = nil
    /// Returns `true` when Down Arrow was consumed (hybrid omnibox navigation).
    var onMoveDown: (() -> Bool)? = nil
    /// Returns `true` when Tab was consumed (hybrid omnibox mode toggle).
    var onTab: (() -> Bool)? = nil
    /// Returns the recalled prompt text when Up Arrow is pressed at offset 0 on an empty draft.
    var onRecallLastPrompt: (() -> String?)? = nil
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
        textView.placeholder = placeholder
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

        if textView.placeholder != placeholder {
            textView.placeholder = placeholder
            textView.needsDisplay = true
        }
        let targetFont = NSFont.systemFont(ofSize: fontSize)
        if textView.font != targetFont {
            textView.font = targetFont
        }
        if !textView.hasMarkedText(), textView.string != text {
            context.coordinator.isApplyingProgrammatic = true
            let clamped = min(textView.selectedRange().location, text.utf16.count)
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

        func applyRecalledPrompt(_ prompt: String) {
            guard let textView else { return }
            isApplyingProgrammatic = true
            textView.string = prompt
            textView.setSelectedRange(NSRange(location: prompt.utf16.count, length: 0))
            textView.undoManager?.removeAllActions(withTarget: textView)
            isApplyingProgrammatic = false
            if parent.text != prompt {
                parent.text = prompt
            }
            textView.needsDisplay = true
            textView.invalidateIntrinsicContentSize()
            textView.scrollRangeToVisible(textView.selectedRange())
        }
    }
}

@MainActor
final class OrbitAskComposerNSTextView: NSTextView {
    private static let returnKeyCodes: Set<UInt16> = [36, 76]
    private static let escapeKeyCode: UInt16 = 53
    private static let upArrowKeyCode: UInt16 = 126
    private static let downArrowKeyCode: UInt16 = 125
    private static let tabKeyCode: UInt16 = 48

    weak var coordinator: OrbitAskComposerTextView.Coordinator?
    var placeholder: String = ""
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
        guard string.isEmpty, !hasMarkedText(), !placeholder.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font ?? NSFont.systemFont(ofSize: 13.5),
            .foregroundColor: NSColor.placeholderTextColor,
        ]
        let origin = NSPoint(
            x: textContainerInset.width + (textContainer?.lineFragmentPadding ?? 0),
            y: textContainerInset.height
        )
        (placeholder as NSString).draw(at: origin, withAttributes: attrs)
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
            super.keyDown(with: event)
            return
        }

        if event.keyCode == Self.escapeKeyCode, modifiers.isEmpty {
            coordinator.syncLiveText()
            _ = coordinator.parent.onEscape()
            return
        }

        if event.keyCode == Self.upArrowKeyCode, modifiers.isEmpty {
            if coordinator.parent.onMoveUp?() == true { return }
            if selectedRange() == NSRange(location: 0, length: 0), string.isEmpty,
                let recalled = coordinator.parent.onRecallLastPrompt?(), !recalled.isEmpty
            {
                coordinator.applyRecalledPrompt(recalled)
                return
            }
            super.keyDown(with: event)
            return
        }

        if event.keyCode == Self.downArrowKeyCode, modifiers.isEmpty {
            if coordinator.parent.onMoveDown?() == true { return }
            super.keyDown(with: event)
            return
        }

        if event.keyCode == Self.tabKeyCode, modifiers.isEmpty {
            if coordinator.parent.onTab?() == true { return }
            super.keyDown(with: event)
            return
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

/// Quiet host switcher rendered when paired Macs are available via Device Link.
struct OrbitAskHostMenu: View {
    // MARK: - Types

    enum Style {
        case inline
        case pill
    }

    // MARK: - Variables

    let ask: AskSessionStore
    let selectedHostID: UUID?
    var isDisabled: Bool = false
    var style: Style = .inline
    let onSelect: (UUID?) -> Void

    @Environment(\.colorScheme) private var colorScheme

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
            switch style {
            case .inline:
                HStack(spacing: 4) {
                    Image(systemName: selectedHost?.symbol ?? "desktopcomputer").font(.system(size: 10.5))
                    Text(verbatim: selectedHost?.name ?? "This Mac").font(.system(size: 11.5)).lineLimit(1)
                }
                .foregroundStyle(.secondary)
            case .pill:
                HStack(spacing: 6) {
                    Image(systemName: selectedHost?.symbol ?? "desktopcomputer")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text(verbatim: selectedHost?.name ?? "This Mac")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.84))
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(isDisabled)
        .help("Switch Mac")
    }
}

// MARK: - Hybrid New Tab Omnibox Routing

enum OrbitNewTabOmniboxRouter {
    // MARK: - Static Variables

    private static let maxSearchOnlyLength = 80
    private static let askLeadWords: Set<String> = [
        "what", "whats", "what's", "why", "how", "who", "when", "where", "which",
        "can", "could", "would", "should", "is", "are", "do", "does", "did",
        "explain", "summarize", "compare", "write", "draft", "make", "create",
        "build", "chart", "plot", "graph", "help", "find", "show", "tell",
        "give", "list", "analyze", "debug", "fix", "check", "translate", "rewrite",
    ]

    // MARK: - Actions

    static func isCommandQuery(_ query: String) -> Bool {
        query.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(">")
    }

    static func looksLikeAddress(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return false }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://")
            || lower == "localhost" || lower.hasPrefix("localhost:") || lower.hasPrefix("localhost/")
            || lower.hasPrefix("127.0.0.1")
        {
            return true
        }
        guard trimmed.contains("."), !trimmed.hasPrefix("."), !trimmed.hasSuffix("."), !trimmed.contains("..") else {
            return false
        }
        let hostAndPort = trimmed.split(separator: "/", maxSplits: 1).first.map(String.init) ?? trimmed
        let host = hostAndPort.split(separator: ":", maxSplits: 1).first.map(String.init) ?? hostAndPort
        let tld = host.split(separator: ".").last.map(String.init) ?? ""
        return tld.count >= 2 && tld.allSatisfy(\.isLetter)
    }

    /// Single source of truth for whether remote OpenSearch suggestions may be queried.
    /// Ambiguous or default-mode drafts never leave the device: remote suggestions require
    /// explicit Search mode (`override == false`), a non-private Space, no Ask context,
    /// single-line input, and core permission.
    static func shouldFetchRemoteSuggestions(
        prompt: String,
        hasAskContext: Bool,
        override: Bool?,
        isPrivateSpace: Bool,
        coreAllowsSuggestions: Bool = true
    ) -> Bool {
        guard override == false, !isPrivateSpace, !hasAskContext, coreAllowsSuggestions else { return false }
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isCommandQuery(trimmed), !trimmed.contains(where: \.isNewline),
            trimmed.count <= maxSearchOnlyLength, !looksLikeAddress(trimmed)
        else { return false }
        return true
    }

    /// Computes whether Return routes to Ask by default purely from the prompt, attached
    /// context, and explicit mode override so async suggestions never shift the Return target.
    static func prefersAskByDefault(prompt: String, hasAskContext: Bool, override: Bool?) -> Bool {
        if isCommandQuery(prompt) { return false }
        if hasAskContext { return true }
        if let override { return override }
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.contains(where: \.isNewline) { return true }
        if looksLikeAddress(trimmed) { return false }
        if trimmed.count > maxSearchOnlyLength { return true }
        if trimmed.contains("?") { return true }
        let words = trimmed.split(whereSeparator: \.isWhitespace)
        if words.count >= 4 { return true }
        if words.count >= 2, let first = words.first {
            let lead = String(first).lowercased().trimmingCharacters(in: .punctuationCharacters)
            if askLeadWords.contains(lead) { return true }
        }
        return false
    }
}
