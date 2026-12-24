import Foundation

/// How much of a reply shows while it is being written. Words come out at the pace the agent writes at on average, from
/// a small buffer, so they arrive evenly however unevenly they were sent, and never much more than a third of a second late.
struct OrbitAskPacer {
    // MARK: - Static Variables

    /// The longest a word waits, and how much is kept in hand, in seconds of writing.
    private static let longestWait = 0.36
    private static let leastWait = 0.2
    /// How long the average pace looks back.
    private static let memory = 0.8

    // MARK: - Variables

    /// How far the text shows, in its UTF-8 bytes, always between two words.
    private(set) var shown: Int
    private var place: Double
    private var received: Int
    private var pace = 0.0
    private var clock = 0.0
    /// How much had come by when, and when it has to show.
    private var due: [(count: Int, time: Double)] = []

    // MARK: - Initializers

    init(shown: Int = 0) { (self.shown, place, received) = (shown, Double(shown), shown) }

    // MARK: - Actions

    /// Moves on by `seconds` in `text`.
    mutating func advance(in text: String.UTF8View, by seconds: Double) {
        let count = text.count
        clock += seconds
        pace += (Double(count - received) / seconds - pace) * (1 - exp(-seconds / Self.memory))
        if count > received { due.append((count, clock + Self.longestWait)) }
        received = count
        due.removeAll { Double($0.count) <= place }
        let waiting = Double(count) - place
        guard waiting > 0 else { return }
        // As slow as keeps every word on time, and no slower than they come while there are enough in hand.
        let least = due.reduce(0) { max($0, (Double($1.count) - place) / max($1.time - clock, seconds)) }
        let speed = max(least, min(pace, waiting / Self.leastWait))
        place = min(Double(count), place + max(speed, 20) * seconds)
        shown = Self.wordEnd(in: text, from: shown, upTo: Int(place))
    }

    /// Whether all of `text` shows, but for a last word that may still go on.
    func isCaughtUp(with text: String.UTF8View) -> Bool { place >= Double(text.count) }

    /// The end of the last whole word before `limit`. A script without spaces breaks between any two characters, and
    /// so does a word that goes on and on.
    private static func wordEnd(in text: String.UTF8View, from start: Int, upTo limit: Int) -> Int {
        var end = start
        var index = text.index(text.startIndex, offsetBy: start)
        for place in start..<limit {
            let byte = text[index]
            index = text.index(after: index)
            let next = index < text.endIndex ? text[index] : 0x20
            let isBreak =
                byte == 0x20 || byte == 0x0A || (next >= 0xE3 && next < 0xF0) || (place - end > 60 && next < 0x80)
            if isBreak { end = place + 1 }
        }
        return end
    }
}
