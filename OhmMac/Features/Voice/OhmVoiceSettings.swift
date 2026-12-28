import AppKit
import OhmMemory
import SwiftUI

/// Dictation and meetings in Settings: what turns them on, what they need, and how words are written.
struct OhmVoiceSettings: View {
    // MARK: - Variables

    let watcher: OhmMenuBarWatcher

    private var dictation: OhmVoiceDictationController { watcher.dictation }

    // MARK: - Body

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                dictating
                Divider()
                meetings
                Divider()
                if dictation.preferences.isDictationEnabled || watcher.preferences.meetingAudioCaptureEnabled {
                    permissions
                    Divider()
                }
                OhmVoiceModeSettings(dictation: dictation)
                Divider()
                OhmVoiceWordSettings(dictation: dictation)
            }
            .toggleStyle(.checkbox)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .onAppear { watcher.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            watcher.refresh()
        }
    }

    private var dictating: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Dictate in any app", isOn: dictation.binding(\.isDictationEnabled))
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("Shortcut")
                    OhmVoiceShortcutRecorder(dictation: dictation)
                    Picker("Shortcut", selection: dictation.binding(\.activation)) {
                        ForEach(OhmVoiceActivation.all) { Text(verbatim: $0.title).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
                OrbitSettingsCaption(
                    dictation.isShortcutTaken
                        ? Text("macOS keeps this shortcut for something else. Choose another.")
                        : Text("Words appear at your cursor. Press Escape to cancel."),
                    isError: dictation.isShortcutTaken)
            }
            .padding(.leading, OrbitSettingsMetrics.checkboxIndent)
            .disabled(!dictation.preferences.isDictationEnabled)
        }
    }

    private var meetings: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Toggle(
                    "Record meetings",
                    isOn: Binding {
                        watcher.preferences.meetingAudioCaptureEnabled
                    } set: { isOn in
                        watcher.update { $0.meetingAudioCaptureEnabled = isOn }
                    })
                OrbitSettingsCaption(
                    Text(
                        "Adds Record Meeting to the menu bar, and keeps transcripts and dictations in the history. Speech is turned into text on this Mac, and no audio is kept."
                    ),
                    underCheckbox: true)
            }
            Toggle("Hear the others through system audio", isOn: dictation.binding(\.capturesSystemAudio))
                .padding(.leading, OrbitSettingsMetrics.checkboxIndent)
                .disabled(!watcher.preferences.meetingAudioCaptureEnabled)
        }
        .disabled(!watcher.preferences.isEnabled)
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 8) {
            OrbitActivityPermissionRow(
                String(localized: "Microphone"), isAllowed: watcher.hasMicrophone,
                canAsk: watcher.canAskForMicrophone, allow: watcher.allowMicrophone)
            OrbitActivityPermissionRow(
                String(localized: "Speech Recognition"), isAllowed: watcher.hasSpeechRecognition,
                canAsk: watcher.canAskForSpeechRecognition, allow: watcher.allowSpeechRecognition)
            if dictation.preferences.isDictationEnabled {
                OrbitActivityPermissionRow(.accessibility, isAllowed: watcher.canPasteDictation, watcher: watcher)
            }
            if watcher.preferences.meetingAudioCaptureEnabled, dictation.preferences.capturesSystemAudio {
                OrbitActivityPermissionRow(.screenRecording, isAllowed: watcher.hasScreenRecording, watcher: watcher)
            }
        }
    }
}

extension OhmVoiceDictationController {
    // MARK: - Actions - Bindings

    func binding<Value>(_ keyPath: WritableKeyPath<OhmVoicePreferences, Value>) -> Binding<Value> {
        Binding {
            self.preferences[keyPath: keyPath]
        } set: { value in
            self.update { $0[keyPath: keyPath] = value }
        }
    }
}

/// Shows the shortcut, and takes the next keys typed once it is pressed.
private struct OhmVoiceShortcutRecorder: View {
    // MARK: - Variables

    let dictation: OhmVoiceDictationController
    @State private var monitor: Any?

    // MARK: - Body

    var body: some View {
        Button {
            if monitor == nil { listen() } else { finish() }
        } label: {
            if monitor == nil { Text(verbatim: dictation.preferences.shortcut.title) } else { Text("Type Keys") }
        }
        .accessibilityLabel("Shortcut")
        .accessibilityValue(dictation.preferences.shortcut.title)
        .onDisappear(perform: finish)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in finish() }
    }

    // MARK: - Actions - Recording

    private func listen() {
        dictation.setRecordingShortcut(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.isARepeat { return nil }
            let shortcut = OhmVoiceShortcut(event: event)
            let isEscape = UInt32(event.keyCode) == OhmVoiceShortcut.escape.keyCode
            MainActor.assumeIsolated {
                guard let shortcut, !isEscape else {
                    if isEscape { finish() } else { NSSound.beep() }
                    return
                }
                dictation.update { $0.shortcut = shortcut }
                finish()
            }
            return nil
        }
    }

    private func finish() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        dictation.setRecordingShortcut(false)
    }
}

/// Which mode is used where, and the person's own modes.
private struct OhmVoiceModeSettings: View {
    // MARK: - Variables

    let dictation: OhmVoiceDictationController
    @State private var openMode: OhmVoiceMode.ID?

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Modes").font(.headline)
            HStack(spacing: 8) {
                Text("Write as")
                Picker("Write as", selection: dictation.binding(\.modeID)) {
                    ForEach(dictation.preferences.modes) { Text(verbatim: $0.name).tag($0.id) }
                }
                .labelsHidden().fixedSize()
                Text("with")
                Picker("Model", selection: dictation.binding(\.engine)) {
                    ForEach(OhmVoiceEngine.all) { Text(verbatim: $0.title).tag($0) }
                }
                .labelsHidden().fixedSize()
            }
            if dictation.preferences.engine == .ask {
                OrbitSettingsCaption(
                    Text(
                        "What you dictate goes to your Ask model. Super also sends the app, the window title, and the selected text. Private and Locked Spaces send nothing."
                    ))
            }
            Toggle("Choose the mode by app and website", isOn: dictation.binding(\.picksModeByPlace))
            VStack(spacing: 0) {
                ForEach(dictation.preferences.modes) { mode in
                    if mode != dictation.preferences.modes.first { Divider() }
                    row(for: mode)
                    if openMode == mode.id { OhmVoiceModeEditor(dictation: dictation, mode: mode) }
                }
            }
            .orbitSettingsBorder()
            Button("Add Mode") {
                let mode = OhmVoiceMode.custom()
                dictation.update { $0.customModes.append(mode) }
                openMode = mode.id
            }
        }
    }

    private func row(for mode: OhmVoiceMode) -> some View {
        Button {
            openMode = openMode == mode.id ? nil : mode.id
        } label: {
            HStack(spacing: 8) {
                Image(systemName: mode.symbol).frame(width: 20).foregroundStyle(.secondary)
                Text(verbatim: mode.name)
                Spacer()
                if !mode.triggers.isEmpty {
                    Text("\(mode.triggers.count) places").foregroundStyle(.secondary).monospacedDigit()
                }
                Image(systemName: openMode == mode.id ? "chevron.down" : "chevron.right")
                    .font(.caption.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .padding(.horizontal, 10).frame(height: 28).contentShape(Rectangle())
        }
        .buttonStyle(OrbitPressButtonStyle(pressedScale: 1, cornerRadius: 6, showsHoverFill: true))
    }
}

private struct OhmVoiceModeEditor: View {
    // MARK: - Variables

    let dictation: OhmVoiceDictationController
    let mode: OhmVoiceMode
    @State private var picksApp = false

    private var isCustom: Bool { dictation.preferences.customModes.contains { $0.id == mode.id } }

    /// One app or website on each line, as the person types them.
    private var places: Binding<String> {
        Binding {
            mode.triggers.joined(separator: "\n")
        } set: { text in
            save { $0.triggers = text.isEmpty ? [] : text.components(separatedBy: "\n") }
        }
    }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isCustom {
                TextField("Name", text: field(\.name)).textFieldStyle(.roundedBorder)
                Text("Instructions").foregroundStyle(.secondary)
                OhmVoiceTextEditor("Instructions", text: field(\.instructions), height: 64)
                if dictation.preferences.engine == .fast {
                    OrbitSettingsCaption(Text("Instructions need Apple Intelligence or your Ask model."))
                }
            }
            Text("Apps and websites, one on each line").foregroundStyle(.secondary)
            OhmVoiceTextEditor("Apps and websites", text: places, height: 64)
            HStack {
                Button("Add App…") { picksApp = true }
                    .ohmPopover(isPresented: $picksApp, arrowEdge: .top) {
                        OrbitActivityAppPicker { app in
                            save { if !$0.triggers.contains(app.id) { $0.triggers.append(app.id) } }
                            picksApp = false
                        }
                    }
                Spacer()
                if isCustom {
                    Button("Delete Mode", role: .destructive) { dictation.update { $0.delete(mode) } }
                }
            }
        }
        .padding(10)
    }

    // MARK: - Actions - Editing

    private func save(_ change: (inout OhmVoiceMode) -> Void) {
        var mode = mode
        change(&mode)
        dictation.update { $0.save(mode) }
    }

    private func field(_ keyPath: WritableKeyPath<OhmVoiceMode, String>) -> Binding<String> {
        Binding {
            mode[keyPath: keyPath]
        } set: { text in
            save { $0[keyPath: keyPath] = text }
        }
    }
}

/// The names and terms to listen for, and what is written in place of what is said.
private struct OhmVoiceWordSettings: View {
    // MARK: - Variables

    let dictation: OhmVoiceDictationController

    private var vocabulary: Binding<String> {
        Binding {
            dictation.preferences.vocabulary.joined(separator: "\n")
        } set: { text in
            dictation.update { $0.vocabulary = text.isEmpty ? [] : text.components(separatedBy: "\n") }
        }
    }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Vocabulary").font(.headline)
            Text("Names and terms to listen for, one on each line").foregroundStyle(.secondary)
            OhmVoiceTextEditor("Vocabulary", text: vocabulary, height: 80)
            Text("Replacements").font(.headline).padding(.top, 6)
            ForEach(dictation.preferences.replacements) { replacement in
                HStack(spacing: 8) {
                    TextField("When you say", text: field(\.spoken, of: replacement))
                    Image(systemName: "arrow.right").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("Write", text: field(\.written, of: replacement))
                    Button("Remove") {
                        dictation.update { $0.replacements.removeAll { $0.id == replacement.id } }
                    }
                    .buttonStyle(.link)
                }
                .textFieldStyle(.roundedBorder)
            }
            Button("Add Replacement") { dictation.update { $0.replacements.append(OhmVoiceReplacement()) } }
        }
    }

    // MARK: - Actions - Editing

    private func field(
        _ keyPath: WritableKeyPath<OhmVoiceReplacement, String>, of replacement: OhmVoiceReplacement
    ) -> Binding<String> {
        Binding {
            replacement[keyPath: keyPath]
        } set: { text in
            dictation.update { preferences in
                guard let index = preferences.replacements.firstIndex(where: { $0.id == replacement.id }) else {
                    return
                }
                preferences.replacements[index][keyPath: keyPath] = text
            }
        }
    }
}

/// A field for several lines.
private struct OhmVoiceTextEditor: View {
    // MARK: - Variables

    let label: LocalizedStringKey
    @Binding var text: String
    let height: CGFloat

    // MARK: - Initializers

    init(_ label: LocalizedStringKey, text: Binding<String>, height: CGFloat) {
        (self.label, _text, self.height) = (label, text, height)
    }

    // MARK: - Body

    var body: some View {
        TextEditor(text: $text).font(.body)
            .padding(.vertical, 6).padding(.horizontal, 3)
            .frame(height: height)
            .orbitSettingsBorder()
            .accessibilityLabel(label)
    }
}

/// What can be done again with something that was said.
struct OhmVoiceEntryActions: View {
    let watcher: OhmMenuBarWatcher
    let entry: ContextEntry

    var body: some View {
        Menu("Copy As", systemImage: "wand.and.sparkles") {
            Group {
                ForEach(watcher.dictation.preferences.modes) { mode in
                    Button(mode.name, systemImage: mode.symbol) { Task { await watcher.rewrite(entry, as: mode) } }
                }
            }
            .labelStyle(.titleAndIcon)
        }
        if !entry.isDictation {
            Button("Summarize Meeting", systemImage: "sparkles") { Task { await watcher.summarize(entry) } }
        }
    }
}
