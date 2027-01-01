import AVFoundation
import Observation
import Speech

/// Writes what the person says into the message field. Nothing said leaves this device or is kept.
@MainActor
@Observable
final class VersoDictation {
    // MARK: - Types

    private enum Phase {
        case idle
        case starting(Task<Void, Never>)
        case listening(Session)
    }

    private struct Session {
        let engine: AVAudioEngine
        let request: SFSpeechAudioBufferRecognitionRequest
        let task: SFSpeechRecognitionTask
        let key: UUID?
        let base: String
        /// What it last left in the field. Other words there are the person's own, or it was sent.
        var written: String
    }

    // MARK: - Static Variables

    static let isAvailable = SFSpeechRecognizer()?.supportsOnDeviceRecognition == true

    // MARK: - Variables

    private var phase = Phase.idle
    var isOn: Bool { if case .idle = phase { false } else { true } }

    // MARK: - Actions

    func toggle(in model: MobileBrowserRootModel) {
        guard !isOn else { return stop() }
        phase = .starting(
            Task {
                let isAllowed = await Self.isAllowed()
                guard !Task.isCancelled else { return }
                if !isAllowed {
                    model.pages.notices.show(
                        .failure(String(localized: "Microphone or speech recognition is turned off in Settings.")))
                }
                guard isAllowed, let session = listen(in: model) else { return stop() }
                phase = .listening(session)
            })
    }

    func stop() {
        switch phase {
        case .idle: return
        case .starting(let asking): asking.cancel()
        case .listening(let session):
            session.engine.stop()
            session.engine.inputNode.removeTap(onBus: 0)
            session.request.endAudio()
            session.task.cancel()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        phase = .idle
    }

    private func listen(in model: MobileBrowserRootModel) -> Session? {
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else { return nil }
        let audio = AVAudioSession.sharedInstance()
        let engine = AVAudioEngine()
        let request = SFSpeechAudioBufferRecognitionRequest()
        (request.requiresOnDeviceRecognition, request.addsPunctuation) = (true, true)
        do {
            try audio.setCategory(.record, mode: .measurement, options: .duckOthers)
            try audio.setActive(true)
            // Without an input, as while a call holds it, a tap would end the app.
            guard engine.inputNode.outputFormat(forBus: 0).sampleRate > 0 else { throw CancellationError() }
            Self.tap(engine.inputNode, into: request)
            try engine.start()
        } catch {
            engine.inputNode.removeTap(onBus: 0)
            try? audio.setActive(false, options: .notifyOthersOnDeactivation)
            model.pages.notices.show(.failure(String(localized: "Couldn’t use the microphone.")))
            return nil
        }
        let task = Self.recognize(request, with: recognizer) { [weak self, weak model] words, isOver in
            Task { @MainActor in if let self, let model { self.hear(words, isOver: isOver, in: model) } }
        }
        let draft = model.askDraft
        let base = draft.last?.isWhitespace == false ? draft + " " : draft
        return Session(
            engine: engine, request: request, task: task, key: model.askDraftKey, base: base, written: draft)
    }

    private func hear(_ words: String?, isOver: Bool, in model: MobileBrowserRootModel) {
        guard case .listening(var session) = phase else { return }
        guard model.askDraftKey == session.key, model.askDraft == session.written else { return stop() }
        if let words, !words.isEmpty {
            session.written = session.base + words
            phase = .listening(session)
            model.send(.typedPrompt(session.written))
        }
        if isOver { stop() }
    }

    // MARK: - Actions - System, which answers on queues of its own

    private nonisolated static func isAllowed() async -> Bool {
        let hears = await withCheckedContinuation { answer in
            SFSpeechRecognizer.requestAuthorization { answer.resume(returning: $0 == .authorized) }
        }
        return hears ? await AVAudioApplication.requestRecordPermission() : false
    }

    private nonisolated static func tap(
        _ input: AVAudioInputNode, into request: SFSpeechAudioBufferRecognitionRequest
    ) {
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in request.append(buffer) }
    }

    private nonisolated static func recognize(
        _ request: SFSpeechAudioBufferRecognitionRequest, with recognizer: SFSpeechRecognizer,
        heard: @escaping @Sendable (String?, Bool) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            heard(result?.bestTranscription.formattedString, error != nil || result?.isFinal == true)
        }
    }
}
