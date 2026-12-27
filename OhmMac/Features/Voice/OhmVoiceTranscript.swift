import Foundation

/// Who said something in a recording: the person at this Mac, or whoever its speakers play.
struct OhmVoiceSpeaker: Hashable, Sendable {
    // MARK: - Static Variables

    static let you = OhmVoiceSpeaker(id: "you", title: String(localized: "You"))
    static let other = OhmVoiceSpeaker(id: "other", title: String(localized: "Other"))

    // MARK: - Variables

    let id: String
    let title: String
}

/// Something one speaker said without a long pause.
struct OhmVoiceUtterance: Equatable, Sendable {
    let speaker: OhmVoiceSpeaker
    let start: Date
    var text: String
}

/// What every speaker said, in the order it was said.
struct OhmVoiceTranscript: Equatable, Sendable {
    // MARK: - Types

    /// What one speaker said before another did, or before the minute changed.
    struct Line: Equatable, Sendable, Identifiable {
        let id: Int
        let speaker: OhmVoiceSpeaker
        let time: String
        var text: String

        var labeled: String { "[\(time) \(speaker.title)] \(text)" }
    }

    // MARK: - Static Variables

    /// How far apart the microphone's copy of a sentence and the sentence itself can begin.
    private static let echoReach: TimeInterval = 10
    /// Fewer words than this can be the same by chance.
    private static let shortestEcho = 5
    private static let echoShare = 0.8

    // MARK: - Variables

    let lines: [Line]

    /// The transcript with the time and speaker of every line.
    var text: String { lines.map(\.labeled).joined(separator: "\n") }
    var isEmpty: Bool { lines.isEmpty }

    // MARK: - Initializers

    /// Puts `utterances` in order. What the microphone picked up from the speakers is said once, by whoever said it.
    init(_ utterances: [OhmVoiceUtterance], calendar: Calendar = .current) {
        let spoken = utterances.filter { !$0.text.isEmpty }
        let others = spoken.filter { $0.speaker == .other }.map { ($0.start, Self.words(of: $0.text)) }
        let kept = spoken.filter { $0.speaker == .other || !Self.isEcho($0, of: others) }
        let ordered = kept.enumerated().sorted {
            ($0.element.start, $0.offset) < ($1.element.start, $1.offset)
        }
        lines = ordered.reduce(into: []) { lines, next in
            let utterance = next.element
            let parts = calendar.dateComponents([.hour, .minute], from: utterance.start)
            let time = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
            if let last = lines.last, last.speaker == utterance.speaker, last.time == time {
                lines[lines.count - 1].text += " " + utterance.text
            } else {
                lines.append(Line(id: lines.count, speaker: utterance.speaker, time: time, text: utterance.text))
            }
        }
    }

    // MARK: - Actions - Echo

    private static func isEcho(_ utterance: OhmVoiceUtterance, of others: [(start: Date, words: [String])]) -> Bool {
        let said = words(of: utterance.text)
        guard said.count >= shortestEcho else { return false }
        let played = others.filter { abs($0.start.timeIntervalSince(utterance.start)) <= echoReach }.flatMap(\.words)
        return Double(sharedCount(said, played)) >= Double(said.count) * echoShare
    }

    private static func words(of text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’" }.map(String.init)
    }

    /// How many words both say in the same order.
    private static func sharedCount(_ first: [String], _ second: [String]) -> Int {
        var row = Array(repeating: 0, count: second.count + 1)
        for word in first {
            var diagonal = 0
            for (index, other) in second.enumerated() {
                let above = row[index + 1]
                row[index + 1] = word == other ? diagonal + 1 : max(above, row[index])
                diagonal = above
            }
        }
        return row.last ?? 0
    }
}

/// One stretch of speech from one speaker. After a pause the recognizer starts its text over, so what it had by then is
/// put aside.
struct OhmVoiceStretch: Sendable {
    // MARK: - Types

    /// Words said without a long pause, and how far into the stretch when the recognizer knows it.
    struct Part: Equatable, Sendable {
        let text: String
        var offset: TimeInterval?
    }

    // MARK: - Variables

    let speaker: OhmVoiceSpeaker
    let start: Date
    private var finished: [OhmVoiceUtterance] = []
    private var latest: [OhmVoiceUtterance] = []
    private var latestText = ""
    private var latestStart: Date?

    var utterances: [OhmVoiceUtterance] { finished + latest }

    // MARK: - Initializers

    init(speaker: OhmVoiceSpeaker, start: Date) { (self.speaker, self.start) = (speaker, start) }

    // MARK: - Actions - Hearing

    /// Takes what the recognizer makes of the speech at `date`, in place of what it made of it before.
    mutating func hear(_ parts: [Part], at date: Date) {
        let text = parts.map(\.text).joined(separator: " ")
        guard !text.isEmpty else { return }
        let startsOver =
            text.count < latestText.count / 2 && text.prefix(8).lowercased() != latestText.prefix(8).lowercased()
        if startsOver {
            finished += latest
            latestStart = nil
        }
        let first = latestStart ?? date
        (latestText, latestStart) = (text, first)
        let floor = finished.last?.start ?? start
        latest = parts.map { part in
            let said = part.offset.map(start.addingTimeInterval) ?? first
            return OhmVoiceUtterance(speaker: speaker, start: min(max(said, floor), max(date, floor)), text: part.text)
        }
    }
}
