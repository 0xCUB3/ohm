import AVFoundation
import Observation
import OhmCore

/// Reads one reply aloud at a time, in the person's own system voice.
@MainActor
@Observable
final class OrbitAskSpeaker: NSObject, AVSpeechSynthesizerDelegate {
    // MARK: - Static Variables

    static let shared = OrbitAskSpeaker()

    // MARK: - Variables

    /// The turn whose reply is being read.
    private(set) var turnID: UUID?
    @ObservationIgnored private var activeUtteranceID: ObjectIdentifier?
    @ObservationIgnored private lazy var voice: AVSpeechSynthesizer = {
        let voice = AVSpeechSynthesizer()
        voice.delegate = self
        return voice
    }()

    // MARK: - Actions

    /// Reads turn `id`'s `reply`, or stops when it is being read.
    func toggle(_ id: UUID, reading reply: String) {
        if turnID == id {
            stop()
            return
        }
        speak(Self.words(of: reply), for: id)
    }

    /// Reads turn `id`'s `reply` from where `quote` starts, or only the quote where it isn't prose.
    func read(_ id: UUID, _ reply: String, from quote: ChatQuote) {
        let words = Self.words(of: reply)
        let start = quote.text.split(whereSeparator: \.isNewline).first.flatMap { words.range(of: $0) }
        speak(start.map { String(words[$0.lowerBound...]) } ?? quote.text, for: id)
    }

    /// What there is to say in `reply`: its prose, without code, tables or equations, falling back to trimmed plain
    /// text when a reply has no prose blocks (such as code-only replies).
    static func words(of reply: String) -> String {
        let prose = BrowserAskMathParser.blocks(in: reply).flatMap { block -> [String] in
            switch block {
            // The marks of a quote aren't words.
            case .paragraph(let text): [text.replacing(/(?m)^(?:[ \t]*>)+[ \t]?/, with: "")]
            case .heading(_, let text): [text]
            case .list(let items): items.map(\.text)
            case .code, .displayMath, .table, .pictures, .details, .divider: []
            }
        }
        .map { String(BrowserAskRichParagraph.inlineMarkdown($0).characters) }
        .joined(separator: "\n\n")
        .trimmingCharacters(in: .whitespacesAndNewlines)
        return prose.isEmpty ? reply.trimmingCharacters(in: .whitespacesAndNewlines) : prose
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        finishUtterance(withID: ObjectIdentifier(utterance))
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        finishUtterance(withID: ObjectIdentifier(utterance))
    }

    private func speak(_ text: String, for id: UUID) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            stop()
            return
        }
        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.voice = Self.preferredVoice()
        // Record the new utterance before stopping the previous one so its async cancellation cannot clear this turn.
        activeUtteranceID = ObjectIdentifier(utterance)
        turnID = id
        if voice.isSpeaking || voice.isPaused { voice.stopSpeaking(at: .immediate) }
        activateAudioSession()
        voice.speak(utterance)
    }

    private func stop() {
        let wasActive = activeUtteranceID != nil || turnID != nil || voice.isSpeaking || voice.isPaused
        activeUtteranceID = nil
        turnID = nil
        if wasActive { voice.stopSpeaking(at: .immediate) }
        if wasActive { deactivateAudioSession() }
    }

    nonisolated private func finishUtterance(withID finishedID: ObjectIdentifier) {
        Task { @MainActor in
            guard activeUtteranceID == finishedID else { return }
            activeUtteranceID = nil
            turnID = nil
            deactivateAudioSession()
        }
    }

    private func activateAudioSession() {
        #if !os(macOS)
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try? session.setActive(true)
        #endif
    }

    private func deactivateAudioSession() {
        #if !os(macOS)
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        #endif
    }

    private static func preferredVoice() -> AVSpeechSynthesisVoice? {
        let identifier = Locale.current.identifier.replacingOccurrences(of: "_", with: "-")
        if let voice = AVSpeechSynthesisVoice(language: identifier) {
            return voice
        }
        if let languageCode = Locale.current.language.languageCode?.identifier {
            if let voice = AVSpeechSynthesisVoice(language: languageCode) {
                return voice
            }
            if let voice = AVSpeechSynthesisVoice.speechVoices().first(where: {
                $0.language.lowercased().hasPrefix(languageCode.lowercased())
            }) {
                return voice
            }
        }
        return AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())
            ?? AVSpeechSynthesisVoice.speechVoices().first
    }
}
