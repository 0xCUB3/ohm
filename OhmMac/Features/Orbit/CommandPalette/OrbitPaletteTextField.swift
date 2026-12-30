import AppKit
import SwiftUI

/// What an address field can take from the pasteboard. Only `text` reads its contents, so that macOS asks about nothing
/// until the person chooses to paste.
@MainActor
@Observable
final class OrbitAddressPasteboard {
    // MARK: - Static Variables

    static let shared = OrbitAddressPasteboard()
    static let symbol = "doc.on.clipboard"
    private static let addressPrefixes = ["http://", "https://", "file://", "www."]
    /// What an address never ends with, so a line that does goes on in the next one.
    private static let unfinishedEndings: Set<Character> = ["?", "&", "=", "#", "%", "-", "_", "+"]
    /// Endings that make a dotted name a file in an address rather than a domain.
    private static let fileExtensions: Set<String> = [
        "asp", "aspx", "avif", "cgi", "css", "csv", "doc", "docx", "gif", "gz", "htm", "html", "ico", "ipynb", "jpeg",
        "jpg", "js", "json", "jsp", "jsx", "md", "mjs", "pdf", "php", "png", "pptx", "py", "rss", "rst", "sh", "shtml",
        "svg", "swift", "tar", "toml", "ts", "tsx", "txt", "wasm", "webp", "xhtml", "xlsx", "xml", "yaml", "yml", "zip",
    ]

    // MARK: - Variables

    /// The pasteboard contents last looked at, and whether they are words to search for.
    private var detected: (changeCount: Int, isSearch: Bool)?

    var title: String {
        detected.map { $0.isSearch && $0.changeCount == NSPasteboard.general.changeCount } == true
            ? String(localized: "Paste and Search") : String(localized: "Paste and Go")
    }
    var hasText: Bool { NSPasteboard.general.availableType(from: [.string, .URL]) != nil }
    /// The copied text on one line, or nil when there is nothing to open.
    var text: String? {
        let board = NSPasteboard.general
        let text = (board.string(forType: .string) ?? board.string(forType: .URL)).map(Self.singleLine)
        return text?.contains { !$0.isWhitespace } == true ? text : nil
    }

    // MARK: - Actions

    /// Learns whether the pasteboard holds a search, for `title`.
    func detect() async {
        let board = NSPasteboard.general
        let changeCount = board.changeCount
        guard detected?.changeCount != changeCount else { return }
        let isSearch: Bool
        if #available(macOS 15.4, *) {
            let found = try? await board.detectedPatterns(for: [\.probableWebURL, \.probableWebSearch])
            isSearch = found.map { $0.contains(\.probableWebSearch) && !$0.contains(\.probableWebURL) } ?? false
        } else {
            // Never read pasteboard contents on hover or menu open; keep the generic title until chosen.
            isSearch = false
        }
        detected = (changeCount, isSearch)
    }

    /// Puts text of several lines on one. An address wrapped across lines is joined again, and any other line break
    /// becomes a space.
    static func singleLine(_ text: String) -> String {
        guard text.contains(where: \.isNewline) else { return text }
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.joined(separator: isWrappedAddress(lines) ? "" : " ")
    }

    /// Whether the lines are one address rather than a list of them or an address among words.
    private static func isWrappedAddress(_ lines: [String]) -> Bool {
        guard lines.count > 1, startsAddress(lines[0]),
            !lines.contains(where: { $0.contains(where: \.isWhitespace) })
        else { return false }
        let hasPathOrQuery =
            if let schemeEnd = lines[0].range(of: "://") {
                lines[0][schemeEnd.upperBound...].contains { $0 == "/" || $0 == "?" || $0 == "#" }
            } else {
                lines[0].contains { $0 == "/" || $0 == "?" || $0 == "#" }
            }
        // Only a path can go on with a file name: after a bare domain, `index.html` is no part of the address.
        for (index, line) in lines.enumerated().dropFirst()
        where startsAnotherAddress(line, after: lines[index - 1], allowsFile: hasPathOrQuery || index > 1) {
            return false
        }
        return hasAddressPrefix(lines[0]) || hasPathOrQuery || lines[1].hasPrefix("/")
    }

    /// Whether `line` is an address of its own (`two.example/b`) rather than more of the one `previous` is part of
    /// (`/index.html`, or `index.html` where a file can follow).
    private static func startsAnotherAddress(_ line: String, after previous: String, allowsFile: Bool) -> Bool {
        if hasAddressPrefix(line) { return true }
        if previous.last.map(unfinishedEndings.contains) == true { return false }
        let name = String(line.prefix { !"/?#".contains($0) })
        guard OrbitCommandPaletteController.looksLikeAddress(name) else { return false }
        return !allowsFile || !fileExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    private static func startsAddress(_ text: String) -> Bool {
        hasAddressPrefix(text) || OrbitCommandPaletteController.looksLikeAddress(text)
    }

    private static func hasAddressPrefix(_ text: String) -> Bool {
        addressPrefixes.contains { text.range(of: $0, options: [.anchored, .caseInsensitive]) != nil }
    }
}

/// Native keyboard-driven single-line text field used by the address bar editor and inline Ask card.
struct OrbitPaletteTextField: NSViewRepresentable {
    // MARK: - Types

    @MainActor
    final class FocusablePaletteTextField: NSTextField, NSTextViewDelegate {
        var onDidFocus: (() -> Void)?
        /// Opens copied text at once. The field's menu offers it only while this is set.
        var onPasteAndGo: ((String) -> Void)?
        private var pendingFocus = false
        private var pendingSelectAll = false

        func requestFocus(selectAll: Bool) {
            pendingFocus = true
            pendingSelectAll = selectAll
            applyFocusIfInWindow()
        }

        override func becomeFirstResponder() -> Bool {
            let became = super.becomeFirstResponder()
            if became { onDidFocus?() }
            return became
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil && pendingFocus { applyFocusIfInWindow() }
        }

        private func applyFocusIfInWindow() {
            guard let window else { return }
            let selectAll = pendingSelectAll
            let expectedText = stringValue
            pendingFocus = false
            window.makeFirstResponder(self)
            applySelection(selectAll: selectAll)
            DispatchQueue.main.async { [weak self] in
                guard let self, let win = self.window, self.stringValue == expectedText,
                    win.firstResponder !== self.currentEditor()
                else { return }
                win.makeFirstResponder(self)
                self.applySelection(selectAll: selectAll)
            }
        }

        private func applySelection(selectAll: Bool) {
            guard let editor = currentEditor() else { return }
            if selectAll {
                editor.selectAll(nil)
            } else {
                editor.selectedRange = NSRange(location: stringValue.utf16.count, length: 0)
            }
        }

        /// Text of several lines, pasted or dropped, goes in on one line as an edit of its own to undo.
        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            guard let replacementString, replacementString.contains(where: \.isNewline) else { return true }
            let line = OrbitAddressPasteboard.singleLine(replacementString)
            if !line.isEmpty {
                textView.breakUndoCoalescing()
                textView.insertText(line, replacementRange: range)
                textView.breakUndoCoalescing()
            }
            return false
        }

        func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
            guard onPasteAndGo != nil else { return menu }
            let pasteboard = OrbitAddressPasteboard.shared
            let item = NSMenuItem(title: pasteboard.title, action: #selector(pasteAndGo(_:)), keyEquivalent: "")
            item.target = self
            item.image = NSImage(systemSymbolName: OrbitAddressPasteboard.symbol, accessibilityDescription: nil)
            let paste = menu.items.firstIndex { $0.action == #selector(NSText.paste(_:)) }
            menu.insertItem(item, at: paste.map { $0 + 1 } ?? 0)
            Task {
                await pasteboard.detect()
                item.title = pasteboard.title
            }
            return menu
        }

        override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
            item.action == #selector(pasteAndGo(_:))
                ? OrbitAddressPasteboard.shared.hasText : super.validateUserInterfaceItem(item)
        }

        @objc private func pasteAndGo(_ sender: Any?) {
            if let text = OrbitAddressPasteboard.shared.text { onPasteAndGo?(text) }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        private static let returnKeyCodes: Set<UInt16> = [36, 76]
        private static let arrowSteps: [UInt16: Int] = [125: 1, 126: -1]
        private static let deletingCommands: Set<Selector> = [
            #selector(NSResponder.deleteBackward(_:)), #selector(NSResponder.deleteForward(_:)),
            #selector(NSResponder.deleteBackwardByDecomposingPreviousCharacter(_:)),
            #selector(NSResponder.deleteWordBackward(_:)), #selector(NSResponder.deleteWordForward(_:)),
            #selector(NSResponder.deleteToBeginningOfLine(_:)), #selector(NSResponder.deleteToEndOfLine(_:)),
            #selector(NSResponder.deleteToBeginningOfParagraph(_:)),
            #selector(NSResponder.deleteToEndOfParagraph(_:)), #selector(NSResponder.deleteToMark(_:)),
        ]
        /// Items of the Edit menu that take text away or put back what was there, which never asks for a completion.
        private static let deletingMenuActions: Set<Selector> = [
            #selector(NSText.cut(_:)), #selector(NSText.delete(_:)), NSSelectorFromString("undo:"),
            NSSelectorFromString("redo:"),
        ]

        var parent: OrbitPaletteTextField
        weak var field: NSTextField?
        var lastFocusRevision: Int = -1
        var isApplyingProgrammatic = false
        private var keyMonitor: Any?
        private var resignKeyObserver: NSObjectProtocol?
        private var menuObservers: [NSObjectProtocol] = []
        /// Whether the edit being made only takes text away.
        private var isDeleting = false
        private weak var observedWindow: NSWindow?
        private var lastReportedModifiers: NSEvent.ModifierFlags = []

        init(parent: OrbitPaletteTextField) { self.parent = parent }

        isolated deinit { stopMonitor() }

        func handleFocusGained() {
            configureEditor()
            startMonitor()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.keyMonitor != nil, let field = self.field, let window = field.window,
                    window.isKeyWindow, window.firstResponder === field.currentEditor()
                else { return }
                self.reportModifiers(NSEvent.modifierFlags)
            }
        }

        func applyProgrammatic(field: NSTextField, editor: NSTextView, value: String, selection: NSRange) {
            isApplyingProgrammatic = true
            field.stringValue = value
            editor.string = value
            editor.setSelectedRange(selection)
            isApplyingProgrammatic = false
        }

        private func replaceText(in editor: NSTextView, with value: String) {
            guard let field else { return }
            applyProgrammatic(
                field: field, editor: editor, value: value,
                selection: NSRange(location: value.utf16.count, length: 0))
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            configureEditor()
            reportModifiers(NSEvent.modifierFlags)
            startMonitor()
        }

        func controlTextDidChange(_ notification: Notification) {
            guard !isApplyingProgrammatic, let field else { return }
            let value = (field.currentEditor() as? NSTextView)?.string ?? field.stringValue
            parent.onEdit(isDeleting)
            if parent.text != value { parent.text = value }
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            stopMonitor()
            reportModifiers([])
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            let modifiers = NSApp.currentEvent?.modifierFlags ?? []
            switch selector {
            case _
            where Self.deletingCommands.contains(selector) && textView.string.isEmpty && parent.onDeleteWhenEmpty():
                return true
            case _ where Self.deletingCommands.contains(selector):
                isDeleting = true
                defer { isDeleting = false }
                return textView.tryToPerform(selector, with: nil)
            case #selector(NSResponder.moveRight(_:)) where hasHighlightedInlineSuffix(in: textView):
                replaceText(in: textView, with: parent.text + parent.inlineSuffix)
                parent.onAcceptInlineCompletion()
                return true
            case #selector(NSResponder.insertBacktab(_:)):
                return false
            case #selector(NSResponder.moveUp(_:)):
                parent.onMoveUp()
                return true
            case #selector(NSResponder.insertTab(_:)) where parent.onTab(isAtEnd(of: textView)):
                return true
            case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertTab(_:)):
                parent.onMoveDown()
                return true
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                syncLiveText()
                parent.onReturn(modifiers)
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                parent.onEscape()
                return true
            default:
                return false
            }
        }

        func stopMonitor() {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
            if let resignKeyObserver { NotificationCenter.default.removeObserver(resignKeyObserver) }
            resignKeyObserver = nil
            menuObservers.forEach(NotificationCenter.default.removeObserver)
            menuObservers = []
            isDeleting = false
            observedWindow = nil
        }

        private func configureEditor() {
            guard let editor = field?.currentEditor() as? NSTextView else { return }
            editor.isAutomaticQuoteSubstitutionEnabled = false
            editor.isAutomaticDashSubstitutionEnabled = false
            editor.isAutomaticTextCompletionEnabled = false
            editor.isAutomaticSpellingCorrectionEnabled = false
        }

        private func hasHighlightedInlineSuffix(in textView: NSTextView) -> Bool {
            guard !parent.inlineSuffix.isEmpty else { return false }
            let range = textView.selectedRange()
            return range.location == parent.text.utf16.count && range.length == parent.inlineSuffix.utf16.count
                && textView.string == parent.text + parent.inlineSuffix
        }

        /// Whether the caret follows everything typed, with or without a completion after it.
        private func isAtEnd(of textView: NSTextView) -> Bool {
            textView.selectedRange() == NSRange(location: textView.string.utf16.count, length: 0)
                || hasHighlightedInlineSuffix(in: textView)
        }

        private func syncLiveText() {
            guard let field else { return }
            if let editor = field.currentEditor() as? NSTextView, hasHighlightedInlineSuffix(in: editor) { return }
            let latest = (field.currentEditor() as? NSTextView)?.string ?? field.stringValue
            if parent.text != latest { parent.text = latest }
        }

        private func reportModifiers(_ raw: NSEvent.ModifierFlags) {
            let relevant = raw.intersection([.command, .option])
            guard relevant != lastReportedModifiers else { return }
            lastReportedModifiers = relevant
            parent.onModifiersChange(relevant)
        }

        private func startMonitor() {
            if keyMonitor == nil {
                keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) {
                    [weak self] event in
                    let window = event.window
                    let type = event.type
                    let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
                    let keyCode = event.keyCode
                    let consumed = MainActor.assumeIsolated { () -> Bool in
                        guard let self, let field = self.field, let editor = field.currentEditor(),
                            window === field.window, window?.firstResponder === editor
                        else { return false }
                        if type == .flagsChanged {
                            self.reportModifiers(mods)
                            return false
                        }
                        guard (editor as? NSTextInputClient)?.hasMarkedText() != true else { return false }
                        if Self.returnKeyCodes.contains(keyCode),
                            !mods.intersection([.command, .shift, .option]).isEmpty
                        {
                            self.syncLiveText()
                            self.parent.onReturn(mods)
                            return true
                        }
                        if mods == .option, let step = Self.arrowSteps[keyCode] {
                            return self.parent.onOptionMove(step)
                        }
                        return false
                    }
                    return consumed ? nil : event
                }
            }

            if menuObservers.isEmpty {
                menuObservers = [NSMenu.willSendActionNotification, NSMenu.didSendActionNotification].map { name in
                    NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) {
                        [weak self] notification in
                        let action = (notification.userInfo?["MenuItem"] as? NSMenuItem)?.action
                        MainActor.assumeIsolated {
                            self?.isDeleting =
                                name == NSMenu.willSendActionNotification
                                && action.map(Self.deletingMenuActions.contains) == true
                        }
                    }
                }
            }

            let currentWindow = field?.window
            guard observedWindow !== currentWindow else { return }
            if let resignKeyObserver {
                NotificationCenter.default.removeObserver(resignKeyObserver)
                self.resignKeyObserver = nil
            }
            observedWindow = currentWindow
            if let currentWindow {
                resignKeyObserver = NotificationCenter.default.addObserver(
                    forName: NSWindow.didResignKeyNotification, object: currentWindow, queue: .main
                ) { [weak self] _ in MainActor.assumeIsolated { self?.reportModifiers([]) } }
            }
        }
    }

    // MARK: - Variables

    @Binding var text: String
    let placeholder: String
    let inlineSuffix: String
    let focusRevision: Int
    let selectAllOnFocus: Bool
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    /// Option with Up (-1) or Down (1); returning false leaves the key to the text field.
    let onOptionMove: (Int) -> Bool
    let onReturn: (NSEvent.ModifierFlags) -> Void
    /// Opens copied text without editing it first, or nil where the field takes no address.
    let onPasteAndGo: ((String) -> Void)?
    let onEscape: () -> Void
    /// Tab's own action, by whether the caret is at the end; returning false lets Tab move the selection down as before.
    let onTab: (_ isAtEnd: Bool) -> Bool
    /// A delete with nothing left to take away; returning false leaves it to the text field.
    let onDeleteWhenEmpty: () -> Bool
    let onAcceptInlineCompletion: () -> Void
    /// Hears of each edit the person makes before `text` changes, and whether it only took text away.
    let onEdit: (_ isDeletion: Bool) -> Void
    let onFieldChange: (NSTextField?) -> Void
    let onModifiersChange: (NSEvent.ModifierFlags) -> Void
    let fontSize: CGFloat

    // MARK: - Actions

    func makeNSView(context: Context) -> FocusablePaletteTextField {
        let field = FocusablePaletteTextField(string: text)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: fontSize, weight: .regular)
        field.placeholderString = placeholder
        field.lineBreakMode = .byClipping
        field.maximumNumberOfLines = 1
        field.usesSingleLineMode = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        let coordinator = context.coordinator
        field.delegate = coordinator
        field.onDidFocus = { [weak coordinator] in coordinator?.handleFocusGained() }
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        coordinator.field = field
        onFieldChange(field)
        return field
    }

    func updateNSView(_ field: FocusablePaletteTextField, context: Context) {
        context.coordinator.parent = self
        field.onPasteAndGo = onPasteAndGo
        if field.placeholderString != placeholder { field.placeholderString = placeholder }
        if field.font?.pointSize != fontSize { field.font = .systemFont(ofSize: fontSize, weight: .regular) }

        let desiredDisplay = text + inlineSuffix
        if let editor = field.currentEditor() as? NSTextView, !editor.hasMarkedText() {
            let selection = editor.selectedRange()
            let typedLen = text.utf16.count
            let suffixLen = inlineSuffix.utf16.count
            let desiredSelection = NSRange(location: typedLen, length: suffixLen)

            if suffixLen > 0 {
                let caretAtEnd =
                    selection.location == typedLen
                    && (selection.length == 0 || selection.location + selection.length == editor.string.utf16.count)
                if editor.string != desiredDisplay || selection != desiredSelection,
                    caretAtEnd || editor.string == text
                {
                    context.coordinator.applyProgrammatic(
                        field: field, editor: editor, value: desiredDisplay, selection: desiredSelection)
                }
            } else if editor.string != text {
                context.coordinator.applyProgrammatic(
                    field: field, editor: editor, value: text, selection: NSRange(location: typedLen, length: 0))
            }
        } else if field.stringValue != desiredDisplay {
            context.coordinator.isApplyingProgrammatic = true
            field.stringValue = desiredDisplay
            context.coordinator.isApplyingProgrammatic = false
        }

        if context.coordinator.lastFocusRevision != focusRevision {
            context.coordinator.lastFocusRevision = focusRevision
            field.requestFocus(selectAll: selectAllOnFocus)
        }
    }

    static func dismantleNSView(_ field: FocusablePaletteTextField, coordinator: Coordinator) {
        coordinator.stopMonitor()
        field.onDidFocus = nil
        field.onPasteAndGo = nil
        coordinator.parent.onFieldChange(nil)
        if field.delegate === coordinator { field.delegate = nil }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
}
