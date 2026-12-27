import AVFoundation
import Accelerate
import Speech
import Synchronization

/// Hands sound, which arrives on a thread of its own, to whichever request listens now, and measures how loud it is.
final class OhmVoiceRelay: Sendable {
    // MARK: - Types

    private struct State: @unchecked Sendable {
        var request: SFSpeechAudioBufferRecognitionRequest?
        var level: Float = 0
    }

    // MARK: - Static Variables

    /// The quietest sound a meter shows, in decibels.
    private static let floor: Float = -50

    // MARK: - Variables

    private let state = Mutex(State())

    /// How loud the last sound was, from 0 to 1.
    var level: Float { state.withLock(\.level) }

    // MARK: - Actions - Listening

    func listen(with request: SFSpeechAudioBufferRecognitionRequest?) {
        let next = State(request: request)
        let previous = state.withLock { current in
            defer { current = next }
            return current
        }
        previous.request?.endAudio()
    }

    func hear(_ buffer: AVAudioPCMBuffer) {
        let samples = buffer.floatChannelData.map { UnsafeBufferPointer(start: $0[0], count: Int(buffer.frameLength)) }
        measured(samples.map(Self.level) ?? 0).request?.append(buffer)
    }

    func hear(_ buffer: CMSampleBuffer) {
        let level = try? buffer.withAudioBufferList { list, _ in
            list.first.map { Self.level(of: UnsafeBufferPointer<Float>($0)) } ?? 0
        }
        measured(level ?? 0).request?.appendAudioSampleBuffer(buffer)
    }

    private func measured(_ level: Float) -> State {
        state.withLock { current in
            current.level = level
            return current
        }
    }

    // MARK: - Actions - Measuring

    /// The root mean square of `samples` on a scale of decibels, as ears hear it.
    static func level(of samples: UnsafeBufferPointer<Float>) -> Float {
        guard let start = samples.baseAddress, !samples.isEmpty else { return 0 }
        var power: Float = 0
        vDSP_rmsqv(start, 1, &power, vDSP_Length(samples.count))
        return min(1, max(0, 1 - 20 * log10(max(power, .leastNormalMagnitude)) / floor))
    }
}

/// Turns what one speaker says into text on this Mac, a stretch at a time. No sound is kept or written to disk.
@MainActor
final class OhmVoiceChannel {
    // MARK: - Types

    /// One word as the recognizer places it in its text and in time.
    struct Word: Equatable, Sendable {
        let location: Int
        let start: TimeInterval
        let end: TimeInterval
    }

    // MARK: - Static Variables

    /// How long the recognizer gets to finish a stretch once its sound ended.
    private static let finishingLimit: Duration = .seconds(5)
    /// How long to wait before listening again after the recognizer gave up at once.
    private static let retryDelay: Duration = .seconds(2)
    /// A silence that parts what one speaker says, so an answer can stand between.
    private nonisolated static let pause: TimeInterval = 1.2

    // MARK: - Variables

    let speaker: OhmVoiceSpeaker
    /// Where the sound goes.
    let relay = OhmVoiceRelay()
    private let recognizer: SFSpeechRecognizer
    private let vocabulary: [String]
    private let changed: @MainActor () -> Void
    private var stretches: [OhmVoiceStretch] = []
    private var unfinished: [Int: SFSpeechRecognitionTask] = [:]
    private var keptCount = 0
    private var isListening = false
    private var listeningSince = ContinuousClock.now

    var utterances: [OhmVoiceUtterance] { stretches.flatMap(\.utterances) }

    // MARK: - Initializers

    /// Nil when this Mac can't recognize the person's language by itself.
    init?(speaker: OhmVoiceSpeaker, vocabulary: [String], changed: @escaping @MainActor () -> Void) {
        guard let recognizer = SFSpeechRecognizer(), recognizer.supportsOnDeviceRecognition, recognizer.isAvailable
        else { return nil }
        (self.speaker, self.recognizer, self.vocabulary, self.changed) = (speaker, recognizer, vocabulary, changed)
    }

    // MARK: - Actions - Listening

    /// Begins a stretch. The one before it ends here, and its last words come in while this one listens already.
    func listen() {
        isListening = true
        let index = stretches.count
        stretches.append(OhmVoiceStretch(speaker: speaker, start: Date()))
        listeningSince = .now
        let request = Self.request(hearing: vocabulary)
        unfinished[index] = Self.recognize(request, with: recognizer) { [weak self] parts, isFinal in
            Task { @MainActor in self?.hear(parts, in: index, isFinal: isFinal) }
        }
        relay.listen(with: request)
    }

    /// Ends the last stretch. The channel hears nothing until it listens again.
    func rest() {
        isListening = false
        relay.listen(with: nil)
    }

    /// Waits for the last words of every stretch but the one that listens now.
    func finish() async {
        let end = isListening ? stretches.count - 1 : stretches.count
        let limit = ContinuousClock.now + Self.finishingLimit
        while unfinished.keys.contains(where: { $0 < end }), ContinuousClock.now < limit {
            try? await Task.sleep(for: .milliseconds(50))
            if Task.isCancelled { return }
        }
        for late in unfinished.keys.filter({ $0 < end }) { unfinished.removeValue(forKey: late)?.cancel() }
    }

    /// What was said in the stretches that ended since this was last asked.
    func takeFinished() -> [OhmVoiceUtterance] {
        let end = isListening ? stretches.count - 1 : stretches.count
        guard keptCount < end else { return [] }
        defer { keptCount = end }
        return stretches[keptCount..<end].flatMap(\.utterances)
    }

    /// What was said in the last `count` stretches, for showing it as it comes in.
    func recent(_ count: Int) -> [OhmVoiceUtterance] { stretches.suffix(count).flatMap(\.utterances) }

    /// Forgets everything said so far, along with what the recognizer has yet to answer for it.
    func forget() {
        for task in unfinished.values { task.cancel() }
        unfinished.removeAll()
        // The places stay taken, so a late answer finds none to go to.
        stretches = stretches.map { OhmVoiceStretch(speaker: $0.speaker, start: $0.start) }
        keptCount = stretches.count
        if isListening { listen() }
    }

    // MARK: - Actions - Transcribing

    /// A request that never leaves this Mac.
    static func request(hearing vocabulary: [String]) -> SFSpeechAudioBufferRecognitionRequest {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.contextualStrings = vocabulary
        return request
    }

    /// Off the main actor, so the recognizer may answer on any queue.
    private nonisolated static func recognize(
        _ request: SFSpeechAudioBufferRecognitionRequest, with recognizer: SFSpeechRecognizer,
        heard: @escaping @Sendable (_ parts: [OhmVoiceStretch.Part], _ isFinal: Bool) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            let parts = result.map { result in
                let words = result.bestTranscription.segments.map {
                    Word(location: $0.substringRange.location, start: $0.timestamp, end: $0.timestamp + $0.duration)
                }
                return Self.parts(of: result.bestTranscription.formattedString, words: words)
            }
            heard(parts ?? [], error != nil || result?.isFinal == true)
        }
    }

    /// Divides `text` where its speaker was silent for a while. Unfinished text has no times to go by and stays whole.
    nonisolated static func parts(of text: String, words: [Word]) -> [OhmVoiceStretch.Part] {
        guard !text.isEmpty else { return [] }
        guard let first = words.first, words.contains(where: { $0.end > 0 }) else {
            return [OhmVoiceStretch.Part(text: text)]
        }
        let whole = text as NSString
        let starts =
            [Word(location: 0, start: first.start, end: first.end)]
            + zip(words, words.dropFirst()).filter { $1.start - $0.end > pause }.map(\.1)
        let ends = starts.dropFirst().map(\.location) + [whole.length]
        return zip(starts, ends).compactMap { start, end in
            guard start.location < end, end <= whole.length else { return nil }
            let part = whole.substring(with: NSRange(location: start.location, length: end - start.location))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return part.isEmpty ? nil : OhmVoiceStretch.Part(text: part, offset: start.start)
        }
    }

    private func hear(_ parts: [OhmVoiceStretch.Part], in index: Int, isFinal: Bool) {
        // A stretch that was forgotten or took too long has no task here.
        guard unfinished[index] != nil else { return }
        stretches[index].hear(parts, at: Date())
        changed()
        guard isFinal else { return }
        unfinished[index] = nil
        // The recognizer ends a stretch itself after a long silence, while the person goes on.
        guard isListening, index == stretches.count - 1 else { return }
        Task {
            if listeningSince.duration(to: .now) < Self.retryDelay { try? await Task.sleep(for: Self.retryDelay) }
            guard isListening, index == stretches.count - 1 else { return }
            listen()
        }
    }
}
