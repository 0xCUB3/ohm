import AppKit
import Observation
import OhmMemory
import Speech

/// Dictation in any app: the person holds or taps a shortcut and talks, and what they said, written the way the mode
/// wants it, appears at their cursor.
///
/// While nothing is dictated there is no audio engine and no recognizer, only the shortcut that macOS watches for.
@MainActor
@Observable
final class OhmVoiceDictationController {
    // MARK: - Types

    enum Phase: Equatable {
        case idle
        case starting
        case listening(since: Date)
        case paused(after: TimeInterval)
        case finishing
        case done(OhmVoiceInserter.Outcome)
        case failed(String)

        var isLive: Bool {
            switch self {
            case .starting, .listening, .paused, .finishing: true
            case .idle, .done, .failed: false
            }
        }
    }

    // MARK: - Static Variables

    /// How long the result stays on screen.
    private static let resultDelay: Duration = .seconds(2.5)
    /// Silence after speech that ends composer dictation automatically.
    private static let composerSilenceTimeout: TimeInterval = 2.2
    /// How long composer dictation waits for the first word.
    private static let composerPatience: TimeInterval = 10
    private static let silenceCheckInterval: Duration = .milliseconds(250)

    /// Whether on-device dictation is supported on this Mac without asking for permission.
    static let isAvailable: Bool = {
        guard Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil,
            let recognizer = SFSpeechRecognizer(),
            recognizer.supportsOnDeviceRecognition,
            recognizer.isAvailable
        else { return false }
        return true
    }()

    /// Joins `spoken` onto `base` without duplicating spaces when refining partial dictation results.
    static func mergingDictation(_ spoken: String, onto base: String) -> String {
        let trimmed = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return base }
        if base.isEmpty { return trimmed }
        return base.last?.isWhitespace == true ? base + trimmed : base + " " + trimmed
    }

    // MARK: - Variables

    private(set) var phase = Phase.idle { didSet { if phase != oldValue { phaseDidChange() } } }
    private(set) var preferences: OhmVoicePreferences
    /// The mode of the dictation in progress, or the one the next begins with.
    private(set) var mode: OhmVoiceMode
    /// The finished text of the last dictation, until its result leaves the screen.
    private(set) var result = ""
    /// Whether macOS refused the shortcut.
    private(set) var isShortcutTaken = false
    /// Whether the active dictation streams directly into Ohm's Ask composer rather than pasting globally.
    private(set) var isDictatingIntoComposer = false
    /// Counts what the recognizer said, so a view that shows the words reads them again.
    private var heardCount = 0

    @ObservationIgnored private unowned let watcher: OhmMenuBarWatcher
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var inserter = OhmVoiceInserter()
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var hotKey: OhmVoiceHotKey?
    @ObservationIgnored private var escapeKey: OhmVoiceHotKey?
    @ObservationIgnored private var channel: OhmVoiceChannel?
    @ObservationIgnored private var microphone: OhmVoiceMicrophone?
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var hiding: Task<Void, Never>?
    /// When the press that began this dictation went down. Nil once it was let go.
    @ObservationIgnored private var pressedAt: Date?
    @ObservationIgnored private var hasChosenMode = false
    @ObservationIgnored private var composerTarget: (@MainActor (String) -> Void)?
    @ObservationIgnored private var composerStop: Task<Void, Never>?
    @ObservationIgnored private var lastHeardText = ""
    @ObservationIgnored private var lastSpokenAt: Date?

    var level: Float { channel?.relay.level ?? 0 }
    /// What was said so far, as far as the recognizer is.
    var spoken: String {
        _ = heardCount
        return channel?.utterances.map(\.text).joined(separator: " ") ?? ""
    }

    // MARK: - Initializers

    init(watcher: OhmMenuBarWatcher, defaults: UserDefaults) {
        (self.watcher, self.defaults) = (watcher, defaults)
        let preferences = OhmVoicePreferences.load(from: defaults)
        (self.preferences, mode) = (preferences, preferences.mode(preferences.modeID))
    }

    // MARK: - Actions - Lifecycle

    func start() {
        isStarted = true
        followShortcut()
    }

    func stop() {
        isStarted = false
        cancel()
        followShortcut()
    }

    func update(_ change: (inout OhmVoicePreferences) -> Void) {
        let previous = preferences
        change(&preferences)
        guard preferences != previous else { return }
        preferences.save(to: defaults)
        if !phase.isLive { mode = preferences.mode(preferences.modeID) }
        if previous.isDictationEnabled != preferences.isDictationEnabled || previous.shortcut != preferences.shortcut {
            followShortcut()
            watcher.dictationDidChange()
        }
    }

    /// Lets the shortcut through to Settings while the person types a new one there.
    func setRecordingShortcut(_ isRecording: Bool) {
        if isRecording { hotKey = nil } else { followShortcut() }
    }

    private func followShortcut() {
        // The keys have to be free before they can be taken again.
        hotKey = nil
        guard isStarted, preferences.isDictationEnabled else {
            isShortcutTaken = false
            return
        }
        hotKey = OhmVoiceHotKey(preferences.shortcut) { [weak self] in
            self?.shortcutDidPress()
        } released: { [weak self] in
            self?.shortcutDidRelease()
        }
        isShortcutTaken = hotKey == nil
    }

    // MARK: - Actions - Shortcut

    private func shortcutDidPress() {
        if phase.isLive { return finish() }
        pressedAt = Date()
        begin()
    }

    private func shortcutDidRelease() {
        guard let pressed = pressedAt else { return }
        pressedAt = nil
        if preferences.activation.endsOnRelease(Date().timeIntervalSince(pressed)) { finish() }
    }

    // MARK: - Actions - Dictating

    /// Starts or finishes dictation straight into the Ask composer, without pasting or sending.
    func toggleComposerDictation(onUpdate: @escaping @MainActor (String) -> Void) {
        if isDictatingIntoComposer, phase.isLive {
            finish()
            return
        }
        guard !phase.isLive else { return }
        guard Self.isAvailable else {
            BrowserNoticeCenter.shared.post(.failure(String(localized: "On-device dictation isn’t available.")))
            return
        }
        guard !ActivitySnapshotReader.isSecureInputActive() else {
            BrowserNoticeCenter.shared.post(.failure(String(localized: "Dictation is off while a password is entered")))
            return
        }
        (hasChosenMode, result, mode) = (false, "", preferences.mode(preferences.modeID))
        (composerTarget, isDictatingIntoComposer, lastHeardText, lastSpokenAt) = (onUpdate, true, "", nil)
        phase = .starting
        running = Task { await listenForComposer() }
    }

    func begin() {
        guard !phase.isLive else { return }
        // A password is never dictated.
        guard !ActivitySnapshotReader.isSecureInputActive() else {
            phase = .failed(String(localized: "Dictation is off while a password is entered"))
            return
        }
        (hasChosenMode, result, mode) = (false, "", preferences.mode(preferences.modeID))
        (composerTarget, isDictatingIntoComposer, lastHeardText, lastSpokenAt) = (nil, false, "", nil)
        phase = .starting
        running = Task { await listen() }
    }

    private func listenForComposer() async {
        guard await authorizeForComposer() else {
            guard phase == .starting, !Task.isCancelled else { return }
            clearComposer()
            silence()
            phase = .idle
            return
        }
        guard phase == .starting, !Task.isCancelled else { return }
        do throws(ContextMeetingAudioCapture.Failure) {
            try startChannel()
            startSilenceWatch()
        } catch {
            guard phase == .starting, !Task.isCancelled else { return }
            clearComposer()
            silence()
            phase = .idle
            BrowserNoticeCenter.shared.post(.failure(error.message))
        }
    }

    /// Asks for microphone and speech recognition once through Ohm's permission flow, and opens the guide if denied.
    private func authorizeForComposer() async -> Bool {
        if ContextMeetingAudioCapture.canAskForMicrophone {
            _ = await BrowserSystemPermissionMonitor.shared.request(.microphone)
        }
        guard ContextMeetingAudioCapture.hasMicrophone else {
            BrowserPermissionGuide.shared.show(.microphone)
            return false
        }
        if ContextMeetingAudioCapture.canAskForSpeechRecognition {
            _ = await BrowserSystemPermissionMonitor.shared.request(.speechRecognition)
        }
        guard ContextMeetingAudioCapture.hasSpeechRecognition else {
            BrowserPermissionGuide.shared.show(.speechRecognition)
            return false
        }
        return true
    }

    private func listen() async {
        do throws(ContextMeetingAudioCapture.Failure) {
            try await ContextMeetingAudioCapture.authorize()
            // Canceled while macOS asked.
            guard phase == .starting, !Task.isCancelled else { return }
            try startChannel()
        } catch {
            guard phase == .starting, !Task.isCancelled else { return }
            silence()
            phase = .failed(error.message)
            return
        }
        // The words come in while Ohm finds out where they go.
        let context = await watcher.voiceContext()
        if phase.isLive, !hasChosenMode, !Task.isCancelled { mode = preferences.mode(for: context) }
    }

    private func startChannel() throws(ContextMeetingAudioCapture.Failure) {
        guard
            let channel = OhmVoiceChannel(
                speaker: .you, vocabulary: preferences.contextualStrings,
                changed: { [weak self] in self?.handleHeard() })
        else { throw .languageUnavailable }
        self.channel = channel
        let microphone = OhmVoiceMicrophone(relay: channel.relay) { [weak self] in self?.finish() }
        self.microphone = microphone
        channel.listen()
        do { try microphone.start() } catch { throw .noMicrophone }
        phase = .listening(since: Date())
    }

    private func handleHeard() {
        heardCount += 1
        guard let composerTarget else { return }
        let words = channel?.utterances.map(\.text).joined(separator: " ") ?? ""
        guard words != lastHeardText else { return }
        lastHeardText = words
        lastSpokenAt = Date()
        composerTarget(words)
    }

    private func startSilenceWatch() {
        composerStop?.cancel()
        let giveUpAt = Date().addingTimeInterval(Self.composerPatience)
        composerStop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.silenceCheckInterval)
                guard let self, self.isDictatingIntoComposer, !Task.isCancelled else { return }
                if Date() >= self.lastSpokenAt?.addingTimeInterval(Self.composerSilenceTimeout) ?? giveUpAt {
                    self.finish()
                    return
                }
            }
        }
    }

    private func clearComposer() {
        composerStop?.cancel()
        (composerStop, composerTarget, isDictatingIntoComposer, lastHeardText, lastSpokenAt) = (
            nil, nil, false, "", nil
        )
    }

    func pause() {
        guard case .listening(let since) = phase else { return }
        microphone?.stop()
        channel?.rest()
        phase = .paused(after: Date().timeIntervalSince(since))
    }

    func resume() {
        guard case .paused(let elapsed) = phase, let channel, let microphone else { return }
        channel.listen()
        do {
            try microphone.start()
            phase = .listening(since: Date().addingTimeInterval(-elapsed))
        } catch {
            finish()
        }
    }

    /// Stops listening and writes the words at the cursor.
    func finish() {
        switch phase {
        case .starting: return cancel()
        case .listening, .paused: break
        case .idle, .finishing, .done, .failed: return
        }
        guard let channel else { return cancel() }
        let target = composerTarget
        composerStop?.cancel()
        composerStop = nil
        phase = .finishing
        microphone?.stop()
        channel.rest()
        running?.cancel()
        running = Task {
            await channel.finish()
            guard !Task.isCancelled else { return }
            let words = channel.utterances.map(\.text).joined(separator: " ")
            silence()
            if let target {
                clearComposer()
                if !words.isEmpty { target(words) }
                phase = .idle
                return
            }
            guard !words.isEmpty else {
                phase = .failed(String(localized: "No speech heard"))
                return
            }
            await write(words)
        }
    }

    /// Ends the dictation and keeps nothing of it.
    func cancel() {
        running?.cancel()
        channel?.forget()
        clearComposer()
        silence()
        phase = .idle
    }

    private func write(_ words: String) async {
        let context = await watcher.voiceContext(readsSelection: mode.readsScreen)
        let formatter = formatter(for: context)
        let text = await formatter.write(words, as: mode)
        guard !Task.isCancelled else { return }
        result = text
        // Text that took a while must not land in an app the person has turned to since.
        let isInPlace = NSWorkspace.shared.frontmostApplication?.processIdentifier == context.pid
        let outcome = await inserter.insert(text, isInPlace: isInPlace)
        watcher.passOverClipboard()
        // Canceled while the text went in, and perhaps another dictation begun.
        if !Task.isCancelled { phase = .done(outcome) }
        await watcher.keepDictation(formatter.replace(in: words), in: context)
    }

    private func silence() {
        microphone?.stop()
        channel?.rest()
        (microphone, channel, pressedAt) = (nil, nil, nil)
    }

    // MARK: - Actions - Results

    /// Uses `mode` for this dictation, or for those to come when there is none.
    func choose(_ mode: OhmVoiceMode) {
        if phase.isLive { (self.mode, hasChosenMode) = (mode, true) } else { update { $0.modeID = mode.id } }
    }

    func copyResult() { copy(result) }

    /// Puts `text` on the clipboard and says so.
    func copy(_ text: String) {
        guard !text.isEmpty else { return }
        inserter.copy(text)
        watcher.passOverClipboard()
        guard !phase.isLive else { return }
        result = text
        phase = .done(.copied)
        hideResult()
    }

    func dismiss() { if !phase.isLive { phase = .idle } }

    func formatter(for context: OhmVoiceContext = OhmVoiceContext()) -> OhmVoiceFormatter {
        OhmVoiceFormatter(
            replacements: preferences.replacements, engine: preferences.engine, context: context,
            modes: preferences.customModes + preferences.modes)
    }

    private func phaseDidChange() {
        hiding?.cancel()
        // Escape belongs to the app in front again as soon as there is nothing to cancel.
        if !phase.isLive {
            escapeKey = nil
        } else if escapeKey == nil {
            escapeKey = OhmVoiceHotKey(.escape) { [weak self] in self?.cancel() }
        }
        switch phase {
        case .done, .failed: hideResult()
        case .idle, .starting, .listening, .paused, .finishing: break
        }
        watcher.voiceOverlay.update()
    }

    private func hideResult() {
        hiding?.cancel()
        hiding = Task {
            try? await Task.sleep(for: Self.resultDelay)
            if !Task.isCancelled { dismiss() }
        }
    }
}
