import AppKit
import SwiftUI

struct OrbitShortcutsSettingsPane: View {
    // MARK: - Types

    struct SearchProvider: BrowserShortcutSearchProviding {
        func matches(_ command: ShortcutCommand, currentShortcut: BrowserShortcut?, query: String) -> Bool {
            let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !needle.isEmpty else { return true }
            return [
                String(localized: command.title), command.searchTerms.map { String(localized: $0) },
                String(localized: command.section.title), currentShortcut?.displayString,
            ].compactMap(\.self).contains { $0.localizedCaseInsensitiveContains(needle) }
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // MARK: - Initializers

    init(shortcuts: BrowserShortcutStore) {
        self.shortcuts = shortcuts
        _model = State(
            initialValue: BrowserShortcutSettingsModel(shortcuts: shortcuts, searchProvider: SearchProvider()))
    }

    var body: some View {
        let groups = model.commandGroups
        OrbitSettingsTable(searchText: $model.searchText, emptyMessage: groups.isEmpty ? "No Shortcuts" : nil) {
            ForEach(groups) { group in
                Section(String(localized: group.section.title)) { ForEach(group.commands) { commandRow(for: $0) } }
            }
        } footer: {
            if let issue = model.validationIssue {
                OrbitSettingsCaption(failure: Self.message(for: issue))
            } else {
                Text(SettingsLabel.shortcutGuidance.text).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            if model.canBringBackShortcuts {
                Button("Undo Reset", action: model.bringBackShortcuts)
            } else {
                Button(String(localized: SettingsLabel.resetOhmShortcuts.text)) {
                    recordingCommand = nil
                    model.resetAllOhmShortcuts()
                }
                .disabled(!model.hasOhmCustomizations)
            }
        }
        .background {
            OrbitShortcutRecorderMonitor(
                isRecording: recordingCommand != nil, onRecord: { finishRecording($0) },
                onClear: { finishRecording(nil) }, onCancel: { recordingCommand = nil },
                onInvalid: { model.reportInvalidShortcut() }
            )
            .allowsHitTesting(false).accessibilityHidden(true)
        }
        .confirmationDialog(
            String(localized: SettingsLabel.shortcutAlreadyInUse.text),
            isPresented: $model.isPresentingConflict, titleVisibility: .visible
        ) {
            Button(String(localized: SettingsLabel.replaceExistingShortcut.text), role: .destructive) {
                model.replacePendingConflict()
            }
            Button("Cancel", role: .cancel) { model.cancelPendingConflict() }
        } message: {
            if let conflict = model.pendingConflict {
                let commands = conflict.conflictingCommands.map { String(localized: $0.title) }.joined(separator: ", ")
                let template =
                    conflict.conflictingCommands.count == 1
                    ? SettingsLabel.shortcutAssignedSingle.text : SettingsLabel.shortcutAssignedMultiple.text
                Text(String(format: String(localized: template), conflict.shortcut.displayString, commands))
            }
        }
    }

    // MARK: - Actions - Reservation

    nonisolated static func isShellReserved(_ shortcut: BrowserShortcut) -> Bool {
        shellReservedShortcuts.contains(shortcut)
    }

    // MARK: - Actions - Rows

    private func finishRecording(_ shortcut: BrowserShortcut?) {
        guard let command = recordingCommand else { return }
        model.record(shortcut, for: command)
        recordingCommand = nil
    }

    private func commandRow(for command: ShortcutCommand) -> some View {
        let isRecording = recordingCommand == command
        let shortcut = model.shortcut(for: command)
        let shortcutLabel =
            isRecording
            ? String(localized: "Type Keys")
            : (shortcut?.displayString ?? String(localized: "None"))
        return HStack {
            Text(command.title).lineLimit(1)
            Spacer(minLength: 8)
            if model.isCustomized(command) {
                Button("Reset shortcut", systemImage: "arrow.counterclockwise") {
                    recordingCommand = nil
                    model.reset(command)
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
                .help("Reset to default").accessibilityLabel("Reset shortcut")
            }
            if model.choosesPreference(command) {
                let title: LocalizedStringResource = "When a website uses the same shortcut"
                Picker(
                    title,
                    selection: Binding(
                        get: { model.preference(for: command) }, set: { model.choose($0, for: command) })
                ) {
                    ForEach(ShortcutPreference.all, id: \.self) { preference in
                        Label(String(localized: preference.title), systemImage: preference.symbol).tag(preference)
                    }
                }
                .labelsHidden().buttonStyle(.borderless).fixedSize().help(title)
            }
            Button {
                model.validationIssue = nil
                withAnimation(OhmMotion.resolved(OhmMotion.micro, reduceMotion: reduceMotion)) {
                    recordingCommand = isRecording ? nil : command
                }
            } label: {
                OrbitShortcutKeycap(shortcut: shortcut, isRecording: isRecording)
            }
            .buttonStyle(OrbitShortcutKeycapButtonStyle())
            .help(String(localized: SettingsLabel.shortcutRecorderHelp.text))
            .accessibilityLabel(
                String(
                    format: String(localized: SettingsLabel.shortcutForCommand.text),
                    String(localized: command.title))
            )
            .accessibilityValue(shortcutLabel)
        }
        .orbitSettingsTableRow()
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
    static func dismantleNSView(_ nsView: MonitorView, coordinator: ()) { nsView.stopMonitoring() }
    private func configure(_ view: MonitorView) {
        (view.isRecording, view.onRecord, view.onClear, view.onCancel, view.onInvalid) = (
            isRecording, onRecord, onClear, onCancel, onInvalid
        )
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
            if newWindow == nil { stopMonitoring() }
            super.viewWillMove(toWindow: newWindow)
        }
        func syncMonitor() {
            guard isRecording, let window else { return stopMonitoring() }
            if monitoredWindow === window, eventMonitor != nil, resignKeyObserver != nil { return }
            stopMonitoring()
            monitoredWindow = window
            let windowNumber = window.windowNumber
            // End active text editing (Filter / sidebar Search) and commit IME composition.
            if window.firstResponder is NSTextView { window.makeFirstResponder(nil) }
            resignKeyObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: window, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.onCancel?() } }
            eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let (keyCode, rawModifiers, isARepeat, eventWindowNumber, captured) = (
                    event.keyCode, event.modifierFlags, event.isARepeat, event.windowNumber,
                    BrowserShortcut(event: event)
                )
                let handled = MainActor.assumeIsolated { [weak self] () -> Bool in
                    self?.handleKey(
                        windowNumber: windowNumber, eventWindowNumber: eventWindowNumber, keyCode: keyCode,
                        rawModifiers: rawModifiers, isARepeat: isARepeat, captured: captured) ?? false
                }
                return handled ? nil : event
            }
        }
        private func handleKey(
            windowNumber: Int, eventWindowNumber: Int, keyCode: UInt16, rawModifiers: NSEvent.ModifierFlags,
            isARepeat: Bool, captured: BrowserShortcut?
        ) -> Bool {
            guard isRecording, let win = window, win.windowNumber == windowNumber,
                eventWindowNumber == windowNumber, win.isKeyWindow, win.attachedSheet == nil,
                NSApp.modalWindow == nil
            else { return false }
            // Yield to focused text input or active IME composition.
            if win.firstResponder is NSTextView
                || (win.firstResponder as? NSTextInputClient)?.hasMarkedText() == true
            {
                onCancel?()
                return false
            }
            if isARepeat { return true }
            if ShortcutModifiers(rawModifiers).intersection(.supported).isEmpty {
                if keyCode == BrowserShortcutHardwareKeyCode.escape.rawValue {
                    onCancel?()
                    return true
                }
                if keyCode == BrowserShortcutHardwareKeyCode.delete.rawValue
                    || keyCode == BrowserShortcutHardwareKeyCode.forwardDelete.rawValue
                {
                    onClear?()
                    return true
                }
            }
            guard let shortcut = captured, shortcut.isValid,
                !OrbitShortcutsSettingsPane.isShellReserved(shortcut),
                !BrowserMacWindowCycling.matches(keyCode: keyCode, modifierFlags: rawModifiers)
            else {
                onInvalid?()
                return true
            }
            onRecord?(shortcut)
            return true
        }
        func stopMonitoring() {
            if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
            if let resignKeyObserver { NotificationCenter.default.removeObserver(resignKeyObserver) }
            (eventMonitor, resignKeyObserver, monitoredWindow) = (nil, nil, nil)
        }
        isolated deinit { stopMonitoring() }
    }
}

// MARK: - Keycap Pill

private struct OrbitShortcutKeycap: View {
    // MARK: - Variables

    let shortcut: BrowserShortcut?
    let isRecording: Bool
    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        pill
            .frame(minWidth: 84, alignment: .trailing)
            .contentShape(.rect)
            .onHover { isHovered = $0 }
    }

    // MARK: - Actions - Drawing

    @ViewBuilder
    private var pill: some View {
        if isRecording {
            Text(String(localized: "Type Keys"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .frame(height: 18)
                .background(Color.accentColor, in: Capsule())
                .shadow(color: Color.accentColor.opacity(colorScheme == .dark ? 0.32 : 0.18), radius: 2, y: 0.5)
        } else if let shortcut {
            let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
            Text(shortcut.displayString)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .tracking(0.5)
                .foregroundStyle(.primary)
                .padding(.horizontal, 7)
                .frame(height: 18)
                .background(Color(nsColor: .quaternarySystemFill), in: shape)
                .overlay {
                    shape.strokeBorder(
                        isHovered ? Color.primary.opacity(0.28) : Color(nsColor: .separatorColor), lineWidth: 0.75)
                }
                .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.25 : 0.06), radius: 0.5, y: 0.75)
        } else {
            let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
            Text(String(localized: "None"))
                .font(.system(size: 11))
                .foregroundStyle(isHovered ? .secondary : .tertiary)
                .padding(.horizontal, 7)
                .frame(height: 18)
                .background {
                    if isHovered {
                        shape.fill(Color(nsColor: .quaternarySystemFill))
                    }
                }
                .overlay {
                    if isHovered {
                        shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.75)
                    }
                }
        }
    }
}

private struct OrbitShortcutKeycapButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.78 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}
