import AppKit
import OhmMemory
import SwiftUI

/// Shows a dictation, and a meeting when the person asks for it, over whatever app is in front. It never takes the
/// keyboard, so the cursor stays where the words go. The panel exists only while it shows something.
@MainActor
final class OhmVoiceOverlayPanel {
    // MARK: - Static Variables

    private static let gap: CGFloat = 24

    // MARK: - Variables

    private unowned let watcher: OhmMenuBarWatcher
    private var panel: NSPanel?

    // MARK: - Initializers

    init(watcher: OhmMenuBarWatcher) { self.watcher = watcher }

    // MARK: - Actions - Showing

    /// Opens, or closes, to match what there is to show.
    func update() {
        let isNeeded =
            (watcher.dictation.phase != .idle && !watcher.dictation.isDictatingIntoComposer)
            || watcher.showsMeetingOverlay
        guard isNeeded != (panel != nil) else { return }
        guard isNeeded else {
            panel?.close()
            panel = nil
            return
        }
        let panel = NSPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.title = String(localized: "Dictation")
        let content = NSHostingView(
            rootView: OhmVoiceOverlayView(watcher: watcher) { [weak self] in self?.fit($0) })
        content.sizingOptions = []
        panel.contentView = content
        self.panel = panel
        fit(content.fittingSize)
        panel.orderFrontRegardless()
    }

    /// Grows upward from where the panel is, which the person may have moved.
    private func fit(_ size: CGSize) {
        guard let panel, size.width > 0, size.height > 0 else { return }
        let screen = panel.screen ?? Self.screenInUse
        let visible = screen?.visibleFrame ?? .zero
        let isPlaced = panel.frame.width > 1
        let middle = isPlaced ? panel.frame.midX : visible.midX
        let bottom = isPlaced ? panel.frame.minY : visible.minY + Self.gap
        let frame = NSRect(
            x: (middle - size.width / 2).rounded(), y: min(bottom, visible.maxY - size.height), width: size.width,
            height: size.height)
        panel.setFrame(frame, display: true)
    }

    private static var screenInUse: NSScreen? {
        NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    }
}

// MARK: - Views

private struct OhmVoiceOverlayView: View {
    // MARK: - Static Variables

    /// Room for the shadow around the glass.
    private static let margin: CGFloat = 24

    // MARK: - Variables

    let watcher: OhmMenuBarWatcher
    let resized: (CGSize) -> Void

    // MARK: - Body

    var body: some View {
        VStack(spacing: 10) {
            if watcher.showsMeetingOverlay { OhmVoiceMeetingCard(watcher: watcher) }
            if watcher.dictation.phase != .idle, !watcher.dictation.isDictatingIntoComposer {
                OhmVoiceDictationPill(dictation: watcher.dictation)
            }
        }
        .padding(Self.margin)
        .fixedSize()
        .onGeometryChange(for: CGSize.self, of: \.size) { resized($0) }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
}

/// How loud a voice is, as bars that move with it.
struct OhmVoiceLevelBars: View {
    // MARK: - Static Variables

    private static let shares: [CGFloat] = [0.45, 0.75, 1, 0.8, 0.5]
    private static let height: CGFloat = 18

    // MARK: - Variables

    let isActive: Bool
    let label: LocalizedStringKey
    /// Read for every frame, since the level changes on the audio thread.
    let level: @MainActor () -> Float
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // MARK: - Body

    var body: some View {
        TimelineView(.animation(minimumInterval: reduceMotion ? 0.25 : 1 / 24, paused: !isActive)) { _ in
            let level = isActive ? CGFloat(level()) : 0
            HStack(spacing: 2) {
                ForEach(Self.shares.indices, id: \.self) { index in
                    Capsule().fill(isActive ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                        .frame(width: 3, height: max(3, Self.height * level * Self.shares[index]))
                }
            }
            .frame(height: Self.height)
            .animation(reduceMotion ? nil : .linear(duration: 1 / 24), value: level)
        }
        .accessibilityElement()
        .accessibilityLabel(label)
    }
}

/// Picks how dictated words are written.
struct OhmVoiceModeMenu: View {
    let dictation: OhmVoiceDictationController

    var body: some View {
        Menu {
            Group {
                ForEach(dictation.preferences.modes) { mode in
                    Toggle(
                        isOn: Binding {
                            dictation.mode == mode
                        } set: { _ in
                            dictation.choose(mode)
                        }
                    ) { Label(mode.name, systemImage: mode.symbol) }
                }
            }
            .labelStyle(.titleAndIcon)
        } label: {
            Label(dictation.mode.name, systemImage: dictation.mode.symbol).labelStyle(.titleAndIcon)
        }
        .menuStyle(.button).controlSize(.small).fixedSize()
        .help("Mode")
    }
}

/// The dictation in progress and what became of it.
private struct OhmVoiceDictationPill: View {
    // MARK: - Static Variables

    private static let width: CGFloat = 340
    private static let buttonSize: CGFloat = 26

    // MARK: - Variables

    let dictation: OhmVoiceDictationController

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if dictation.phase.isLive {
                let words = dictation.spoken
                if !words.isEmpty {
                    Text(verbatim: words).lineLimit(3).truncationMode(.head)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            HStack(spacing: 8) {
                switch dictation.phase {
                case .idle: EmptyView()
                case .starting:
                    ProgressView().controlSize(.small)
                    Text("Starting…").foregroundStyle(.secondary)
                    Spacer()
                    cancel
                case .listening(let since):
                    OhmVoiceLevelBars(isActive: true, label: "Microphone level") { dictation.level }
                    Text(since, style: .timer).monospacedDigit().foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    OhmVoiceModeMenu(dictation: dictation)
                    button("pause.fill", "Pause", dictation.pause)
                    cancel
                    button("checkmark", "Finish", dictation.finish)
                case .paused:
                    OhmVoiceLevelBars(isActive: false, label: "Microphone level") { 0 }
                    Text("Paused").foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    OhmVoiceModeMenu(dictation: dictation)
                    button("play.fill", "Resume", dictation.resume)
                    cancel
                    button("checkmark", "Finish", dictation.finish)
                case .finishing:
                    ProgressView().controlSize(.small)
                    Text("Writing…").foregroundStyle(.secondary)
                    Spacer()
                    cancel
                case .done(let outcome):
                    Label(Self.title(of: outcome), systemImage: "checkmark.circle")
                    Spacer()
                    if outcome == .inserted { button("doc.on.doc", "Copy", dictation.copyResult) }
                    button("xmark", "Close", dictation.dismiss)
                case .failed(let message):
                    Label {
                        Text(verbatim: message).lineLimit(2)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(OhmStatusTone.warning.color)
                    }
                    Spacer()
                    button("xmark", "Close", dictation.dismiss)
                }
            }
            .frame(minHeight: Self.buttonSize)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .frame(width: Self.width)
        .orbitFloatingSurface(in: RoundedRectangle(cornerRadius: 21, style: .continuous), prominence: .pill)
        .accessibilityElement(children: .contain)
    }

    private var cancel: some View { button("xmark", "Cancel", dictation.cancel) }

    private func button(
        _ symbol: String, _ title: LocalizedStringKey, _ action: @escaping () -> Void
    ) -> some View {
        OrbitButton(systemImage: symbol, accessibilityLabel: title, size: Self.buttonSize, iconSize: 12, action: action)
    }

    // MARK: - Actions - Wording

    private static func title(of outcome: OhmVoiceInserter.Outcome) -> LocalizedStringKey {
        switch outcome {
        case .inserted: "Inserted"
        case .insertedAndCopied: "Inserted and copied"
        case .copied: "Copied to clipboard"
        }
    }
}

/// The meeting being recorded with what is said in it, or the finished one with its summary.
private struct OhmVoiceMeetingCard: View {
    // MARK: - Static Variables

    private static let width: CGFloat = 400
    private static let textHeight: CGFloat = 220
    private static let buttonSize: CGFloat = 26

    // MARK: - Variables

    let watcher: OhmMenuBarWatcher
    @State private var isExpanded = true

    // MARK: - Body

    var body: some View {
        let audio = watcher.meetingAudio
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if audio.isActive { live(audio) } else { finished(audio) }
                button("xmark", "Close", watcher.hideMeetingOverlay)
            }
            .frame(minHeight: Self.buttonSize)
            if isExpanded || !audio.isActive { text(audio) }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .frame(width: Self.width)
        .orbitFloatingSurface(in: RoundedRectangle(cornerRadius: 21, style: .continuous), prominence: .popover)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func live(_ audio: ContextMeetingAudioCapture) -> some View {
        if let start = audio.startedAt {
            Image(systemName: "record.circle").foregroundStyle(OhmStatusTone.danger.color).accessibilityHidden(true)
            Text(start, style: .timer).monospacedDigit()
        } else {
            Text("Paused").foregroundStyle(.secondary)
        }
        OhmVoiceLevelBars(isActive: audio.isRecording, label: "Microphone level") { audio.microphoneLevel }
        if audio.systemAudio == .on {
            OhmVoiceLevelBars(isActive: audio.isRecording, label: "System audio level") { audio.systemLevel }
        }
        Spacer(minLength: 4)
        button(isExpanded ? "chevron.down" : "chevron.up", isExpanded ? "Hide Transcript" : "Show Transcript") {
            isExpanded.toggle()
        }
        if audio.isRecording {
            button("pause.fill", "Pause", watcher.pauseMeeting)
        } else {
            button("play.fill", "Resume", watcher.resumeMeeting)
        }
        button("stop.fill", "Stop Meeting", watcher.stopMeeting)
    }

    @ViewBuilder
    private func finished(_ audio: ContextMeetingAudioCapture) -> some View {
        if audio.isBusy {
            ProgressView().controlSize(.small)
            Text(verbatim: audio.liveStatus ?? "").foregroundStyle(.secondary)
            Spacer()
        } else if let message = audio.errorMessage {
            Text(verbatim: message)
            Spacer()
        } else {
            Text("Meeting").fontWeight(.semibold)
            Spacer()
            if watcher.canSummarizeMeeting, watcher.meetingSummary.text == nil {
                Button("Summarize Meeting", systemImage: "sparkles", action: watcher.summarizeMeeting)
                    .controlSize(.small)
                    .disabled(watcher.meetingSummary == .writing)
            }
            button("doc.on.doc", "Copy", watcher.copyMeeting)
        }
    }

    @ViewBuilder
    private func text(_ audio: ContextMeetingAudioCapture) -> some View {
        switch watcher.meetingSummary {
        case .written(let summary):
            ScrollView {
                OrbitAskMarkdownView(text: summary, fontSize: 13).frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: Self.textHeight)
        case .writing:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Summarizing…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: Self.textHeight)
        case .none, .failed:
            if watcher.meetingSummary == .failed {
                Text("The summary couldn’t be written.").foregroundStyle(.secondary)
            }
            let lines = audio.transcript.lines
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(lines) { line in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: "\(line.speaker.title) · \(line.time)")
                                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                            Text(verbatim: line.text).fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .defaultScrollAnchor(.bottom)
            .defaultScrollAnchor(.top, for: .alignment)
            .frame(height: Self.textHeight)
            .overlay { if lines.isEmpty { Text("Nothing said yet").foregroundStyle(.secondary) } }
            if audio.isActive { OhmVoiceSystemAudioHint(watcher: watcher) }
        }
    }

    private func button(
        _ symbol: String, _ title: LocalizedStringKey, _ action: @escaping () -> Void
    ) -> some View {
        OrbitButton(systemImage: symbol, accessibilityLabel: title, size: Self.buttonSize, iconSize: 12, action: action)
    }
}

/// Says why only the microphone is heard, and how to hear the others.
struct OhmVoiceSystemAudioHint: View {
    let watcher: OhmMenuBarWatcher

    var body: some View {
        switch watcher.meetingAudio.systemAudio {
        case .off, .on: EmptyView()
        case .notAllowed:
            HStack(spacing: 8) {
                Text("Only your microphone is heard.").foregroundStyle(.secondary)
                Button("Turn On System Audio") { watcher.openSystemSettings(for: .screenRecording) }
                    .buttonStyle(.link)
            }
            .font(.subheadline)
        case .failed:
            Text("System audio isn’t available. Your microphone is still heard.")
                .font(.subheadline).foregroundStyle(.secondary)
        }
    }
}
