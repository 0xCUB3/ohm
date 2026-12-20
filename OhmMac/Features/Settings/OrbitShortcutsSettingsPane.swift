import AppKit
import SwiftUI

struct OrbitShortcutsSettingsPane: View {
    // MARK: - Types

    struct SearchProvider: BrowserShortcutSearchProviding {
        func matches(
            _ command: ShortcutCommand,
            currentShortcut: BrowserShortcut?,
            query: String
        ) -> Bool {
            let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !needle.isEmpty else { return true }
            if String(localized: command.title).localizedCaseInsensitiveContains(needle) {
                return true
            }
            if let searchTerms = command.searchTerms,
                String(localized: searchTerms).localizedCaseInsensitiveContains(needle)
            {
                return true
            }
            if String(localized: command.section.title).localizedCaseInsensitiveContains(needle) {
                return true
            }
            if let displayString = currentShortcut?.displayString,
                displayString.localizedCaseInsensitiveContains(needle)
            {
                return true
            }
            return false
        }
    }

    // MARK: - Static Variables

    nonisolated private static let shellReservedShortcuts: Set<BrowserShortcut> = [
        BrowserShortcut(key: .character("q"), modifiers: .command),
        BrowserShortcut(key: .character(","), modifiers: .command),
    ]

    // MARK: - Variables

    let shortcuts: BrowserShortcutStore

    @State private var model: BrowserShortcutSettingsModel
    @State private var recordingCommand: ShortcutCommand?
    @State private var confirmingResetAll = false

    // MARK: - Initializers

    init(shortcuts: BrowserShortcutStore) {
        self.shortcuts = shortcuts
        _model = State(
            initialValue: BrowserShortcutSettingsModel(
                shortcuts: shortcuts,
                searchProvider: SearchProvider()
            )
        )
    }

    var body: some View {
        let groups = model.commandGroups

        Form {
            Section {
                TextField("Filter", text: $model.searchText, prompt: Text("Filter shortcuts…"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)

                if let issue = model.validationIssue {
                    Label(Self.message(for: issue), systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(OhmStatusTone.warning.color)
                }

                if model.hasOhmCustomizations {
                    HStack {
                        Spacer()
                        Button(String(localized: SettingsLabel.resetOhmShortcuts.text), role: .destructive) {
                            confirmingResetAll = true
                        }
                    }
                }
            } footer: {
                Text(SettingsLabel.shortcutGuidance.text)
            }

            if groups.isEmpty {
                Section {
                    Text(
                        String(
                            format: String(localized: SettingsLabel.noResultsForQuery.text),
                            model.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                        )
                    )
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 12)
                }
            } else {
                ForEach(groups) { group in
                    Section(String(localized: group.section.title)) {
                        ForEach(group.commands) { command in
                            commandRow(for: command)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .background {
            OrbitShortcutRecorderMonitor(
                isRecording: recordingCommand != nil,
                onRecord: { shortcut in
                    guard let command = recordingCommand else { return }
                    model.record(shortcut, for: command)
                    recordingCommand = nil
                },
                onClear: {
                    guard let command = recordingCommand else { return }
                    model.record(nil, for: command)
                    recordingCommand = nil
                },
                onCancel: {
                    recordingCommand = nil
                },
                onInvalid: {
                    model.reportInvalidShortcut()
                }
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .confirmationDialog(
            String(localized: SettingsLabel.shortcutAlreadyInUse.text),
            isPresented: $model.isPresentingConflict,
            titleVisibility: .visible
        ) {
            Button(String(localized: SettingsLabel.replaceExistingShortcut.text), role: .destructive) {
                model.replacePendingConflict()
            }
            Button("Cancel", role: .cancel) {
                model.cancelPendingConflict()
            }
        } message: {
            if let conflict = model.pendingConflict {
                let commands = conflict.conflictingCommands
                    .map { String(localized: $0.title) }
                    .joined(separator: ", ")
                let template =
                    conflict.conflictingCommands.count == 1
                    ? SettingsLabel.shortcutAssignedSingle.text
                    : SettingsLabel.shortcutAssignedMultiple.text
                Text(String(format: String(localized: template), conflict.shortcut.displayString, commands))
            }
        }
        .confirmationDialog(
            String(localized: SettingsLabel.resetAllShortcutsQuestion.text),
            isPresented: $confirmingResetAll,
            titleVisibility: .visible
        ) {
            Button(String(localized: SettingsLabel.resetOhmShortcuts.text), role: .destructive) {
                recordingCommand = nil
                model.resetAllOhmShortcuts()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(SettingsLabel.resetAllShortcutsMessage.text)
        }
    }

    // MARK: - Actions - Reservation

    nonisolated static func isShellReserved(_ shortcut: BrowserShortcut) -> Bool {
        shellReservedShortcuts.contains(shortcut)
    }

    // MARK: - Actions - Rows

    private func commandRow(for command: ShortcutCommand) -> some View {
        let isRecording = recordingCommand == command
        let shortcutLabel =
            isRecording
            ? String(localized: SettingsLabel.typeShortcut.text)
            : (model.shortcut(for: command)?.displayString ?? String(localized: "None"))

        return HStack(spacing: 10) {
            Image(systemName: command.symbol)
                .foregroundStyle(.secondary)
                .frame(width: 18, alignment: .center)
                .accessibilityHidden(true)

            Text(command.title)
                .lineLimit(1)

            Spacer(minLength: 8)

            if model.choosesPreference(command) {
                Picker(
                    "When a website uses the same shortcut",
                    selection: Binding(
                        get: { model.preference(for: command) },
                        set: { model.choose($0, for: command) }
                    )
                ) {
                    ForEach(ShortcutPreference.all, id: \.self) { preference in
                        Label(String(localized: preference.title), systemImage: preference.symbol)
                            .tag(preference)
                    }
                }
                .labelsHidden()
                .fixedSize()
                .help("When a website uses the same shortcut")
            }

            Button {
                model.validationIssue = nil
                recordingCommand = isRecording ? nil : command
            } label: {
                Text(shortcutLabel)
                    .font(.system(.callout, design: isRecording ? .default : .monospaced))
                    .foregroundStyle(isRecording ? Color.accentColor : Color.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .frame(minWidth: 68)
                    .background {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isRecording ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.06))
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(
                                isRecording ? Color.accentColor : Color.primary.opacity(0.14),
                                lineWidth: isRecording ? 1.5 : 0.75
                            )
                    }
            }
            .buttonStyle(.plain)
            .help(String(localized: SettingsLabel.shortcutRecorderHelp.text))
            .accessibilityLabel(
                String(
                    format: String(localized: SettingsLabel.shortcutForCommand.text),
                    String(localized: command.title)
                )
            )
            .accessibilityValue(shortcutLabel)

            if model.isCustomized(command) {
                Button {
                    recordingCommand = nil
                    model.reset(command)
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Reset to default")
                .accessibilityLabel("Reset shortcut")
            }
        }
    }

    // MARK: - Actions - Messaging

    private static func message(for issue: BrowserShortcutValidationIssue) -> String {
        switch issue {
        case .invalidShortcut:
            return String(localized: SettingsLabel.invalidShortcutWithCommand.text)
        case .reservedByOhm(let shortcut, let commands):
            let names = commands.map { String(localized: $0.title) }.joined(separator: ", ")
            return String(localized: "\(shortcut.displayString) is reserved for \(names).")
        }
    }
}

// MARK: - Window-Scoped Key Recorder

private struct OrbitShortcutRecorderMonitor: NSViewRepresentable {
    let isRecording: Bool
    let onRecord: (BrowserShortcut) -> Void
    let onClear: () -> Void
    let onCancel: () -> Void
    let onInvalid: () -> Void

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        configure(view)
        return view
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        configure(nsView)
        nsView.syncMonitor()
    }

    static func dismantleNSView(_ nsView: MonitorView, coordinator: ()) {
        nsView.stopMonitoring()
    }

    private func configure(_ view: MonitorView) {
        view.isRecording = isRecording
        view.onRecord = onRecord
        view.onClear = onClear
        view.onCancel = onCancel
        view.onInvalid = onInvalid
    }

    final class MonitorView: NSView {
        var isRecording = false
        var onRecord: ((BrowserShortcut) -> Void)?
        var onClear: (() -> Void)?
        var onCancel: (() -> Void)?
        var onInvalid: (() -> Void)?

        private weak var monitoredWindow: NSWindow?
        private var eventMonitor: Any?
        private var resignKeyObserver: NSObjectProtocol?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            syncMonitor()
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil {
                stopMonitoring()
            }
            super.viewWillMove(toWindow: newWindow)
        }

        func syncMonitor() {
            guard isRecording, let window else {
                stopMonitoring()
                return
            }
            if monitoredWindow === window, eventMonitor != nil, resignKeyObserver != nil {
                return
            }
            stopMonitoring()

            monitoredWindow = window
            let windowNumber = window.windowNumber
            // End any active text editing (Filter / sidebar Search) and commit IME composition.
            if window.firstResponder is NSTextView {
                window.makeFirstResponder(nil)
            }

            resignKeyObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.onCancel?()
                }
            }

            eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let keyCode = event.keyCode
                let rawModifiers = event.modifierFlags
                let modifiers = ShortcutModifiers(rawModifiers)
                let isARepeat = event.isARepeat
                let eventWindowNumber = event.windowNumber
                let capturedShortcut = BrowserShortcut(event: event)

                let handled = MainActor.assumeIsolated { [weak self] () -> Bool in
                    guard let self, self.isRecording,
                        let win = self.window,
                        win.windowNumber == windowNumber,
                        eventWindowNumber == windowNumber,
                        win.isKeyWindow,
                        win.attachedSheet == nil,
                        NSApp.modalWindow == nil
                    else { return false }

                    // If the user focused a text field (Filter / Search) or began IME composition,
                    // stop recording and let the key reach the text input normally.
                    if win.firstResponder is NSTextView
                        || (win.firstResponder as? NSTextInputClient)?.hasMarkedText() == true
                    {
                        self.onCancel?()
                        return false
                    }

                    if isARepeat { return true }

                    if modifiers.intersection(.supported).isEmpty {
                        if keyCode == BrowserShortcutHardwareKeyCode.escape.rawValue {
                            self.onCancel?()
                            return true
                        }
                        if keyCode == BrowserShortcutHardwareKeyCode.delete.rawValue
                            || keyCode == BrowserShortcutHardwareKeyCode.forwardDelete.rawValue
                        {
                            self.onClear?()
                            return true
                        }
                    }

                    guard let shortcut = capturedShortcut,
                        shortcut.isValid,
                        !OrbitShortcutsSettingsPane.isShellReserved(shortcut),
                        !BrowserMacWindowCycling.matches(keyCode: keyCode, modifierFlags: rawModifiers)
                    else {
                        self.onInvalid?()
                        return true
                    }

                    self.onRecord?(shortcut)
                    return true
                }
                return handled ? nil : event
            }
        }

        func stopMonitoring() {
            if let eventMonitor {
                NSEvent.removeMonitor(eventMonitor)
                self.eventMonitor = nil
            }
            if let resignKeyObserver {
                NotificationCenter.default.removeObserver(resignKeyObserver)
                self.resignKeyObserver = nil
            }
            monitoredWindow = nil
        }

        isolated deinit {
            stopMonitoring()
        }
    }
}
