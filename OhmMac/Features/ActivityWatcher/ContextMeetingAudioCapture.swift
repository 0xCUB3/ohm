import AVFoundation
import Foundation
import Speech

/// Turns a meeting into text on this Mac, from the moment a person presses Record Meeting until they stop, for Context
/// Awareness: what they say into the microphone, and what the others say through this Mac's sound.
///
/// No sound is ever written to disk or sent anywhere. Each half minute of speech is finished on its own, so what was
/// said is kept as the meeting goes on and the recognizer never holds a long recording.
@MainActor
@Observable
final class ContextMeetingAudioCapture {
    // MARK: - Types

    enum Failure: Error {
        case microphoneOff
        case speechRecognitionOff
        case languageUnavailable
        case noMicrophone

        var message: String {
            switch self {
            case .microphoneOff: String(localized: "Microphone access is off")
            case .speechRecognitionOff: String(localized: "Speech Recognition is off")
            case .languageUnavailable: String(localized: "On-device speech recognition isn’t ready for this language")
            case .noMicrophone: String(localized: "No microphone found")
            }
        }
    }

    /// Whether the others in a meeting are heard. The microphone is, whatever this says.
    enum SystemAudio {
        case off
        case on
        case notAllowed
        case failed
    }

    private enum Phase {
        case idle
        case starting
        case recording(since: Date)
        case paused(after: TimeInterval)
        case finishing
        case failed(Failure)
    }

    // MARK: - Static Variables

    private static let stretchLength: Duration = .seconds(30)
    /// How much of a long meeting is put together again for every word that comes in.
    private static let shownStretches = 20

    // MARK: - Variables

    private var phase = Phase.idle
    private(set) var systemAudio = SystemAudio.off
    /// The last meeting's transcript, in memory, until the next one or until the person forgets it.
    private(set) var finished: OhmVoiceTranscript?
    /// Counts what the recognizers said, so a view that shows the transcript reads it again.
    private var heardCount = 0
    /// Everyone who is heard, each with a recognizer of their own.
    @ObservationIgnored private var channels: [OhmVoiceChannel] = []
    @ObservationIgnored private var microphone: OhmVoiceMicrophone?
    @ObservationIgnored private var systemTap: OhmSystemAudioTap?
    @ObservationIgnored private var preferences = OhmVoicePreferences()
    @ObservationIgnored private var turning: Task<Void, Never>?
    /// Keeps a stretch, or with `isWhole` the finished meeting in place of its stretches.
    @ObservationIgnored private let record: @MainActor (_ text: String, _ isWhole: Bool) async -> Void

    /// When the meeting began, as if it had never been paused. Nil while it isn't being recorded.
    var startedAt: Date? { if case .recording(let since) = phase { since } else { nil } }
    var isRecording: Bool { startedAt != nil }
    var isPaused: Bool { if case .paused = phase { true } else { false } }
    /// Whether there is a meeting to stop, paused or not.
    var isActive: Bool { isRecording || isPaused }
    var isBusy: Bool {
        switch phase {
        case .starting, .finishing: true
        case .idle, .recording, .paused, .failed: false
        }
    }
    var errorMessage: String? { if case .failed(let failure) = phase { failure.message } else { nil } }
    var liveStatus: String? {
        switch phase {
        case .idle: nil
        case .starting: String(localized: "Starting…")
        case .recording: String(localized: "Recording Meeting")
        case .paused: String(localized: "Meeting Paused")
        case .finishing: String(localized: "Saving Transcript…")
        case .failed(let failure): failure.message
        }
    }

    var microphoneLevel: Float { level(of: .you) }
    var systemLevel: Float { level(of: .other) }

    /// What was said in the last minutes, or in all of the last meeting once it ended.
    var transcript: OhmVoiceTranscript {
        _ = heardCount
        return finished ?? transcript(of: channels.flatMap { $0.recent(Self.shownStretches) })
    }

    static var hasMicrophone: Bool { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }
    static var hasSpeechRecognition: Bool { SFSpeechRecognizer.authorizationStatus() == .authorized }

    /// Whether macOS still asks the person, rather than only taking the answer in System Settings.
    static var canAskForMicrophone: Bool { AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined }
    static var canAskForSpeechRecognition: Bool { SFSpeechRecognizer.authorizationStatus() == .notDetermined }

    // MARK: - Initializers

    init(record: @escaping @MainActor (_ text: String, _ isWhole: Bool) async -> Void) { self.record = record }

    // MARK: - Actions - Permissions

    /// Asks for what listening needs, which macOS does once each. Only a person's own click or keys lead here.
    static func authorize() async throws(Failure) {
        guard await requestMicrophone() else { throw .microphoneOff }
        guard await requestSpeechRecognition() else { throw .speechRecognitionOff }
    }

    /// Asks for the microphone, which macOS does once. Only a person's own click leads here.
    static func requestMicrophone() async -> Bool {
        if canAskForMicrophone {
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        }
        return hasMicrophone
    }

    /// Asks for speech recognition, which macOS does once. A build that doesn't say why it asks would be ended for it.
    static func requestSpeechRecognition() async -> Bool {
        if canAskForSpeechRecognition,
            Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil
        {
            await askForSpeechRecognition()
        }
        return hasSpeechRecognition
    }

    /// Off the main actor, since macOS answers on a queue of its own.
    private nonisolated static func askForSpeechRecognition() async {
        await withCheckedContinuation { done in SFSpeechRecognizer.requestAuthorization { _ in done.resume() } }
    }

    // MARK: - Actions - Recording

    func start(with preferences: OhmVoicePreferences) async {
        guard !isActive, !isBusy else { return }
        phase = .starting
        do throws(Failure) {
            try await Self.authorize()
            // Stopped while macOS asked.
            guard case .starting = phase else { return }
            (self.preferences, finished, channels) = (preferences, nil, [])
            systemAudio = !preferences.capturesSystemAudio ? .off : OhmSystemAudioTap.isAllowed ? .on : .notAllowed
            let you = try channel(for: .you)
            microphone = OhmVoiceMicrophone(relay: you.relay) { [weak self] in self?.microphoneWasLost() }
            if systemAudio == .on {
                let others = try channel(for: .other)
                systemTap = OhmSystemAudioTap(relay: others.relay) { [weak self] in self?.systemAudio = .failed }
            }
            try listen()
            phase = .recording(since: Date())
        } catch {
            silence()
            (channels, microphone, systemTap, phase) = ([], nil, nil, .failed(error))
        }
    }

    func pause() {
        guard case .recording(let since) = phase else { return }
        silence()
        phase = .paused(after: Date().timeIntervalSince(since))
        Task {
            await finishStretches()
            await keepFinished()
        }
    }

    func resume() {
        guard case .paused(let elapsed) = phase else { return }
        do throws(Failure) {
            try listen()
            phase = .recording(since: Date().addingTimeInterval(-elapsed))
        } catch {
            fail(error)
        }
    }

    /// Stops listening at once, then keeps the whole transcript.
    func stop() async {
        if case .starting = phase { phase = .idle }
        guard isActive else { return }
        phase = .finishing
        silence()
        await finishStretches()
        let whole = transcript(of: channels.flatMap(\.utterances))
        if !whole.isEmpty {
            finished = whole
            await record(whole.text, true)
        }
        (channels, microphone, systemTap, phase) = ([], nil, nil, .idle)
    }

    /// Forgets what was said so far, once the person deleted it from the history. Sound from before then can't bring
    /// it back.
    func forgetTranscript() {
        finished = nil
        for channel in channels { channel.forget() }
        heardCount += 1
    }

    private func channel(for speaker: OhmVoiceSpeaker) throws(Failure) -> OhmVoiceChannel {
        guard
            let channel = OhmVoiceChannel(
                speaker: speaker, vocabulary: preferences.contextualStrings,
                changed: { [weak self] in self?.heardCount += 1 })
        else { throw .languageUnavailable }
        channels.append(channel)
        return channel
    }

    private func listen() throws(Failure) {
        for channel in channels { channel.listen() }
        do { try microphone?.start() } catch { throw .noMicrophone }
        if let systemTap {
            systemAudio = .on
            // The meeting goes on with the microphone alone when macOS has no sound to give.
            Task { do { try await systemTap.start() } catch { systemAudio = .failed } }
        }
        turnStretches()
    }

    private func microphoneWasLost() { fail(.noMicrophone) }

    /// Saves what there is and says why the meeting ended.
    private func fail(_ failure: Failure) {
        Task {
            await stop()
            phase = .failed(failure)
        }
    }

    private func silence() {
        turning?.cancel()
        turning = nil
        microphone?.stop()
        systemTap?.stop()
        for channel in channels { channel.rest() }
    }

    private func level(of speaker: OhmVoiceSpeaker) -> Float {
        channels.first { $0.speaker == speaker }?.relay.level ?? 0
    }

    // MARK: - Actions - Transcribing

    /// Ends each stretch when its time is up and keeps it once its words are final. The next one listens already.
    private func turnStretches() {
        turning = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.stretchLength)
                guard !Task.isCancelled, let self else { return }
                for channel in channels { channel.listen() }
                await finishStretches()
                guard !Task.isCancelled else { return }
                await keepFinished()
            }
        }
    }

    private func finishStretches() async { for channel in channels { await channel.finish() } }

    private func keepFinished() async {
        let part = transcript(of: channels.flatMap { $0.takeFinished() })
        if !part.isEmpty { await record(part.text, false) }
    }

    /// What everyone said in order, in the person's own spellings.
    private func transcript(of utterances: [OhmVoiceUtterance]) -> OhmVoiceTranscript {
        let formatter = OhmVoiceFormatter(replacements: preferences.replacements)
        return OhmVoiceTranscript(
            utterances.map { utterance in
                OhmVoiceUtterance(
                    speaker: utterance.speaker, start: utterance.start, text: formatter.replace(in: utterance.text))
            })
    }
}
