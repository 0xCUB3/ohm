import AppKit
import SwiftUI

/// Native keyboard-driven single-line text field used by the address bar editor and inline Ask card.
struct OrbitPaletteTextField: NSViewRepresentable {
    // MARK: - Types

    @MainActor
    final class FocusablePaletteTextField: NSTextField {
        var onDidFocus: (() -> Void)?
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
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        private static let returnKeyCodes: Set<UInt16> = [36, 76]
        private static let arrowSteps: [UInt16: Int] = [125: 1, 126: -1]

        var parent: OrbitPaletteTextField
        weak var field: NSTextField?
        var lastFocusRevision: Int = -1
        var isApplyingProgrammatic = false
        private var keyMonitor: Any?
        private var resignKeyObserver: NSObjectProtocol?
        private weak var observedWindow: NSWindow?
        private var lastReportedModifiers: NSEvent.ModifierFlags = []

        init(parent: OrbitPaletteTextField) {
            self.parent = parent
        }

        isolated deinit {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            if let resignKeyObserver { NotificationCenter.default.removeObserver(resignKeyObserver) }
        }

        func handleFocusGained() {
            configureEditor()
            startMonitor()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.keyMonitor != nil,
                    let field = self.field,
                    let window = field.window,
                    window.isKeyWindow,
                    window.firstResponder === field.currentEditor()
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

        func controlTextDidBeginEditing(_ notification: Notification) {
            configureEditor()
            reportModifiers(NSEvent.modifierFlags)
            startMonitor()
        }

        func controlTextDidChange(_ notification: Notification) {
            guard !isApplyingProgrammatic, let field else { return }
            let value = (field.currentEditor() as? NSTextView)?.string ?? field.stringValue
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
            case #selector(NSResponder.deleteBackward(_:)) where hasHighlightedInlineSuffix(in: textView):
                if let field {
                    applyProgrammatic(
                        field: field,
                        editor: textView,
                        value: parent.text,
                        selection: NSRange(location: parent.text.utf16.count, length: 0)
                    )
                }
                parent.onDeleteInlineCompletion?()
                return true
            case #selector(NSResponder.moveRight(_:)) where hasHighlightedInlineSuffix(in: textView):
                let accepted = parent.text + parent.inlineSuffix
                if let field {
                    applyProgrammatic(
                        field: field,
                        editor: textView,
                        value: accepted,
                        selection: NSRange(location: accepted.utf16.count, length: 0)
                    )
                }
                parent.onAcceptInlineCompletion?()
                return true
            case #selector(NSResponder.insertBacktab(_:)):
                return false
            case #selector(NSResponder.moveUp(_:)):
                guard let up = parent.onMoveUp else { return false }
                up()
                return true
            case #selector(NSResponder.insertTab(_:)) where parent.onTab?() == true:
                return true
            case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertTab(_:)):
                guard let down = parent.onMoveDown else { return false }
                down()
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
            return range.location == parent.text.utf16.count
                && range.length == parent.inlineSuffix.utf16.count
                && textView.string == parent.text + parent.inlineSuffix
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
            parent.onModifiersChange?(relevant)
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
                        if Self.returnKeyCodes.contains(keyCode),
                            !mods.intersection([.command, .shift, .option]).isEmpty,
                            (editor as? NSTextInputClient)?.hasMarkedText() != true
                        {
                            self.syncLiveText()
                            self.parent.onReturn(mods)
                            return true
                        }
                        if mods == .option, let step = Self.arrowSteps[keyCode],
                            (editor as? NSTextInputClient)?.hasMarkedText() != true
                        {
                            return self.parent.onOptionMove?(step) == true
                        }
                        return false
                    }
                    return consumed ? nil : event
                }
            }

            let currentWindow = field?.window
            if observedWindow !== currentWindow {
                if let resignKeyObserver {
                    NotificationCenter.default.removeObserver(resignKeyObserver)
                    self.resignKeyObserver = nil
                }
                observedWindow = currentWindow
                if let currentWindow {
                    resignKeyObserver = NotificationCenter.default.addObserver(
                        forName: NSWindow.didResignKeyNotification,
                        object: currentWindow,
                        queue: .main
                    ) { [weak self] _ in
                        MainActor.assumeIsolated { self?.reportModifiers([]) }
                    }
                }
            }
        }
    }

    // MARK: - Variables

    @Binding var text: String
    let placeholder: String
    var inlineSuffix: String = ""
    let focusRevision: Int
    let selectAllOnFocus: Bool
    var onMoveUp: (() -> Void)?
    var onMoveDown: (() -> Void)?
    /// Option with Up (-1) or Down (1); returning false leaves the key to the text field.
    var onOptionMove: ((Int) -> Bool)?
    let onReturn: (NSEvent.ModifierFlags) -> Void
    let onEscape: () -> Void
    /// Tab's own action; returning false lets Tab move the selection down as before.
    var onTab: (() -> Bool)? = nil
    var onAcceptInlineCompletion: (() -> Void)? = nil
    var onDeleteInlineCompletion: (() -> Void)? = nil
    var onFieldChange: ((NSTextField?) -> Void)? = nil
    var onModifiersChange: ((NSEvent.ModifierFlags) -> Void)? = nil
    var fontSize: CGFloat = 15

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
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        let coordinator = context.coordinator
        field.delegate = coordinator
        field.onDidFocus = { [weak coordinator] in coordinator?.handleFocusGained() }
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        coordinator.field = field
        onFieldChange?(field)
        return field
    }

    func updateNSView(_ field: FocusablePaletteTextField, context: Context) {
        context.coordinator.parent = self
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
        coordinator.parent.onFieldChange?(nil)
        if field.delegate === coordinator { field.delegate = nil }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }
}
