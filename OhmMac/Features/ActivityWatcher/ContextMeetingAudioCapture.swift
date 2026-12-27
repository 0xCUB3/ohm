import AVFoundation
import OhmMemory
import Speech
import Synchronization

/// Turns what the microphone hears into text on this Mac, from the moment a person presses Record Meeting until they
/// stop, for Context Awareness.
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

    private enum Phase {
        case idle
        case starting
        case recording(since: Date)
        case finishing
        case failed(Failure)
    }

    /// Hands the microphone's buffers, which arrive on the audio thread, to whichever request listens now.
    private final class Relay: Sendable {
        private struct Listener: @unchecked Sendable { let request: SFSpeechAudioBufferRecognitionRequest }

        private let listener = Mutex<Listener?>(nil)

        func listen(with request: SFSpeechAudioBufferRecognitionRequest?) {
            let next = request.map(Listener.init)
            let previous = listener.withLock { current in
                defer { current = next }
                return current
            }
            previous?.request.endAudio()
        }

        func hear(_ buffer: AVAudioPCMBuffer) { listener.withLock { $0 }?.request.append(buffer) }
    }

    /// One stretch of speech. After a pause the recognizer starts its text over, so what it had by then is put aside.
    private struct Stretch {
        private var finished: [String] = []
        private var latest = ""

        var text: String { (finished + [latest]).filter { !$0.isEmpty }.joined(separator: " ") }

        mutating func hear(_ text: String) {
            guard !text.isEmpty else { return }
            let startsOver =
                text.count < latest.count / 2 && text.prefix(8).lowercased() != latest.prefix(8).lowercased()
            if startsOver { finished.append(latest) }
            latest = text
        }
    }

    // MARK: - Static Variables

    private static let stretchLength: Duration = .seconds(30)
    /// How long the recognizer gets to finish a stretch once its sound ended.
    private static let finishingLimit: Duration = .seconds(5)
    /// How long to wait before listening again after the recognizer gave up at once.
    private static let retryDelay: Duration = .seconds(2)

    // MARK: - Variables

    private var phase = Phase.idle
    /// Everything said so far, by stretch, so the finished meeting can be kept whole.
    @ObservationIgnored private var transcript: [Int: Stretch] = [:]
    @ObservationIgnored private var keptCount = 0
    @ObservationIgnored private var stretch = 0
    @ObservationIgnored private var stretchStart = ContinuousClock.now
    @ObservationIgnored private var unfinished: [Int: SFSpeechRecognitionTask] = [:]
    @ObservationIgnored private var recognizer: SFSpeechRecognizer?
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var relay = Relay()
    @ObservationIgnored private var turning: Task<Void, Never>?
    @ObservationIgnored private var routeChange: (any NSObjectProtocol)?
    /// Keeps a stretch, or with `isWhole` the finished meeting in place of its stretches.
    @ObservationIgnored private let record: @MainActor (_ text: String, _ isWhole: Bool) async -> Void

    var startedAt: Date? { if case .recording(let since) = phase { since } else { nil } }
    var isRecording: Bool { startedAt != nil }
    var isBusy: Bool {
        switch phase {
        case .starting, .finishing: true
        case .idle, .recording, .failed: false
        }
    }
    var elapsed: TimeInterval { startedAt.map { Date().timeIntervalSince($0) } ?? 0 }
    var errorMessage: String? { if case .failed(let failure) = phase { failure.message } else { nil } }
    var liveStatus: String? {
        switch phase {
        case .idle: nil
        case .starting: String(localized: "Starting…")
        case .recording: String(localized: "Recording Meeting")
        case .finishing: String(localized: "Saving Transcript…")
        case .failed(let failure): failure.message
        }
    }

    static var hasMicrophone: Bool { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }
    static var hasSpeechRecognition: Bool { SFSpeechRecognizer.authorizationStatus() == .authorized }

    /// Whether macOS still asks the person, rather than only taking the answer in System Settings.
    static var canAskForMicrophone: Bool { AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined }
    static var canAskForSpeechRecognition: Bool { SFSpeechRecognizer.authorizationStatus() == .notDetermined }

    // MARK: - Initializers

    init(record: @escaping @MainActor (_ text: String, _ isWhole: Bool) async -> Void) { self.record = record }

    // MARK: - Actions - Permissions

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

    func start() async {
        guard !isRecording, !isBusy else { return }
        phase = .starting
        do throws(Failure) {
            guard await Self.requestMicrophone() else { throw .microphoneOff }
            guard await Self.requestSpeechRecognition() else { throw .speechRecognitionOff }
            // Stopped while macOS asked.
            guard case .starting = phase else { return }
            guard let recognizer = SFSpeechRecognizer(), recognizer.supportsOnDeviceRecognition,
                recognizer.isAvailable
            else { throw .languageUnavailable }
            (self.recognizer, transcript, stretch, keptCount) = (recognizer, [:], 0, 0)
            try listen()
            beginStretch()
            phase = .recording(since: Date())
            turnStretches()
        } catch {
            silence()
            phase = .failed(error)
        }
    }

    /// Stops listening at once, then keeps the whole transcript.
    func stop() async {
        if case .starting = phase { phase = .idle }
        guard isRecording else { return }
        phase = .finishing
        silence()
        await finishStretches()
        let whole = (0...stretch).compactMap { transcript[$0]?.text }.filter { !$0.isEmpty }
        if !whole.isEmpty { await record(whole.joined(separator: "\n"), true) }
        (transcript, recognizer, phase) = ([:], nil, .idle)
    }

    /// Forgets what was said so far, once the person deleted it from the history, and rotates the active
    /// recognizer stretch so buffered audio from before the clear cannot restore cleared speech.
    func forgetTranscript() {
        for task in unfinished.values { task.cancel() }
        unfinished.removeAll()
        transcript.removeAll()
        if isRecording {
            stretch += 1
            keptCount = stretch
            beginStretch()
        } else {
            keptCount = stretch + 1
        }
    }

    private func listen() throws(Failure) {
        let engine = AVAudioEngine()
        let format = engine.inputNode.outputFormat(forBus: 0)
        // Installing a tap without a device to listen to raises an exception that Swift can't catch.
        guard format.sampleRate > 0, format.channelCount > 0 else { throw .noMicrophone }
        Self.tap(engine.inputNode, format: format, into: relay)
        engine.prepare()
        do { try engine.start() } catch { throw .noMicrophone }
        self.engine = engine
        // Dispatch asynchronously off the notification thread so tearing down AVAudioEngine never deadlocks.
        routeChange = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.microphoneDidChange() }
        }
    }

    /// Off the main actor, since the buffers arrive on the audio thread.
    private nonisolated static func tap(_ input: AVAudioInputNode, format: AVAudioFormat, into relay: Relay) {
        input.installTap(onBus: 0, bufferSize: 4_096, format: format) { buffer, _ in relay.hear(buffer) }
    }

    /// Listens to the new device after the person changed it, or saves what there is when none is left.
    private func microphoneDidChange() {
        guard isRecording else { return }
        stopEngine()
        do throws(Failure) {
            try listen()
        } catch {
            Task {
                await stop()
                phase = .failed(error)
            }
        }
    }

    private func stopEngine() {
        if let routeChange { NotificationCenter.default.removeObserver(routeChange) }
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        (engine, routeChange) = (nil, nil)
    }

    private func silence() {
        turning?.cancel()
        turning = nil
        stopEngine()
        relay.listen(with: nil)
    }

    // MARK: - Actions - Transcribing

    /// Ends each stretch when its time is up and keeps it once its words are final. The next one listens already.
    private func turnStretches() {
        turning = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.stretchLength)
                guard !Task.isCancelled, let self else { return }
                let ended = stretch
                stretch += 1
                beginStretch()
                await finish(through: ended)
                guard !Task.isCancelled else { return }
                await keepFinished(through: ended)
            }
        }
    }

    private func beginStretch() {
        guard let recognizer else { return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        let index = stretch
        stretchStart = .now
        transcript[index] = Stretch()
        unfinished[index] = Self.recognize(request, with: recognizer) { [weak self] text, isFinal in
            Task { @MainActor in self?.hear(text, in: index, isFinal: isFinal) }
        }
        relay.listen(with: request)
    }

    /// Off the main actor, so the recognizer may answer on any queue.
    private nonisolated static func recognize(
        _ request: SFSpeechAudioBufferRecognitionRequest, with recognizer: SFSpeechRecognizer,
        heard: @escaping @Sendable (_ text: String?, _ isFinal: Bool) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            heard(result?.bestTranscription.formattedString, error != nil || result?.isFinal == true)
        }
    }

    private func hear(_ text: String?, in index: Int, isFinal: Bool) {
        guard transcript[index] != nil else { return }
        if let text { transcript[index]?.hear(text) }
        guard isFinal else { return }
        unfinished[index] = nil
        // The recognizer ends a stretch itself after a long silence, while the meeting goes on.
        guard isRecording, index == stretch else { return }
        Task {
            if stretchStart.duration(to: .now) < Self.retryDelay { try? await Task.sleep(for: Self.retryDelay) }
            guard isRecording, index == stretch else { return }
            stretch += 1
            beginStretch()
        }
    }

    private func finishStretches() async { await finish(through: stretch) }

    private func finish(through index: Int) async {
        let limit = ContinuousClock.now + Self.finishingLimit
        while unfinished.keys.contains(where: { $0 <= index }), ContinuousClock.now < limit {
            try? await Task.sleep(for: .milliseconds(100))
            if Task.isCancelled { return }
        }
        for late in unfinished.keys.filter({ $0 <= index }) { unfinished.removeValue(forKey: late)?.cancel() }
    }

    private func keepFinished(through index: Int) async {
        guard keptCount <= index else { return }
        let text = (keptCount...index).compactMap { transcript[$0]?.text }.filter { !$0.isEmpty }
        keptCount = index + 1
        if !text.isEmpty { await record(text.joined(separator: "\n"), false) }
    }
}
