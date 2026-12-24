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
    @ObservationIgnored private lazy var voice: AVSpeechSynthesizer = {
        let voice = AVSpeechSynthesizer()
        voice.delegate = self
        return voice
    }()

    // MARK: - Actions

    /// Reads turn `id`'s `reply`, or stops when it is being read.
    func toggle(_ id: UUID, reading reply: String) {
        let isReading = turnID == id
        voice.stopSpeaking(at: .immediate)
        turnID = isReading ? nil : id
        guard !isReading else { return }
        voice.speak(AVSpeechUtterance(string: Self.words(of: reply)))
    }

    /// Reads turn `id`'s `reply` from where `quote` starts, or only the quote where it isn't prose.
    func read(_ id: UUID, _ reply: String, from quote: ChatQuote) {
        voice.stopSpeaking(at: .immediate)
        turnID = id
        let words = Self.words(of: reply)
        let start = quote.text.split(whereSeparator: \.isNewline).first.flatMap { words.range(of: $0) }
        voice.speak(AVSpeechUtterance(string: start.map { String(words[$0.lowerBound...]) } ?? quote.text))
    }

    /// What there is to say in `reply`: its prose, without code, tables or equations.
    private static func words(of reply: String) -> String {
        BrowserAskMathParser.blocks(in: reply).flatMap { block -> [String] in
            switch block {
            // The marks of a quote aren't words.
            case .paragraph(let text): [text.replacing(/(?m)^(?:[ \t]*>)+[ \t]?/, with: "")]
            case .heading(_, let text): [text]
            case .list(let items): items.map(\.text)
            case .code, .displayMath, .table, .pictures, .details, .divider: []
            }
        }.map { String(BrowserAskRichParagraph.inlineMarkdown($0).characters) }.joined(separator: "\n\n")
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in if !voice.isSpeaking { turnID = nil } }
    }
}
