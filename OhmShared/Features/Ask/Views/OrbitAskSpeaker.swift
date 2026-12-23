import AVFoundation
import Observation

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

    /// What there is to say in `reply`: its prose, without code, tables or equations.
    private static func words(of reply: String) -> String {
        BrowserAskMathParser.blocks(in: reply).flatMap { block -> [String] in
            switch block {
            case .paragraph(let text), .heading(_, let text): [text]
            case .list(let items): items.map(\.text)
            case .code, .displayMath, .table, .picture, .details, .divider: []
            }
        }.map { String(BrowserAskRichParagraph.inlineMarkdown($0).characters) }.joined(separator: "\n\n")
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in if !voice.isSpeaking { turnID = nil } }
    }
}
