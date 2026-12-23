import Observation
import OhmCore
import SwiftUI

/// The part of a turn a text shows.
struct OrbitAskSource: Hashable {
    let turnID: UUID
    let place: ChatQuote.Place
    /// The turn's prompt, and what its step did, which a quote names.
    let prompt: String
    var step: String?

    init(_ place: ChatQuote.Place, of turn: BrowserAskTurn) {
        turnID = turn.id
        self.place = place
        prompt = turn.displayPrompt
        guard case .step(let id) = place, let step = turn.steps.first(where: { $0.id == id }) else { return }
        self.step = [OrbitAskWorkSummary.label(of: step, isNamed: true), step.detail].compactMap(\.self)
            .joined(separator: " ")
    }
}

extension EnvironmentValues {
    @Entry var orbitAskSource: OrbitAskSource?
    @Entry var orbitAskQuoting: OrbitAskQuoting?
}

/// Quoting in one chat: the words selected in it, the quote being commented on, and the one being gone to. A selection
/// runs over every text of the same part of a turn, as over one page.
@MainActor
@Observable
final class OrbitAskQuoting {
    // MARK: - Types

    /// What is selected, placed in the chat's content.
    struct Picked: Equatable {
        /// Nil when it is too long to quote.
        let quote: ChatQuote?
        let lines: [CGRect]
        /// Where the pointer let go, as tall as its line.
        let end: CGRect
        let isBackward: Bool
        /// What the chat shows of itself.
        let window: CGRect
    }

    /// Where the chat goes: to a turn, or to words in it.
    struct Goal: Equatable {
        let turnID: UUID
        var quote: ChatQuote?
    }

    struct Comment: Equatable {
        let quoteID: UUID
        /// What was said before, and what is being written.
        let kept: String
        var words: String
        /// Where a quote just made is, which goes again when its comment is canceled. Nil for one in the message field.
        var place: CGRect?
        var isBackward = false
    }

    // MARK: - Static Variables

    /// What a turn gone to keeps above it.
    private static let margin: CGFloat = 36
    private static let pulse: (length: Double, times: Double, hold: Double, fade: Double) = (0.65, 1.5, 1.575, 0.45)

    // MARK: - Variables

    private(set) var picked: Picked?
    var comment: Comment?
    private(set) var goal: Goal?
    /// Counts up each time a comment is sent rather than saved.
    private(set) var sends = 0
    /// Whether the keyboard goes to what the selection offers.
    var isAimed = false

    @ObservationIgnored private weak var ask: AskSessionStore?
    @ObservationIgnored private var chatID: UUID?
    @ObservationIgnored private let texts = NSHashTable<OrbitAskTextView>.weakObjects()
    /// The view the selection began in.
    @ObservationIgnored private weak var origin: OrbitAskTextView?
    /// What the chat's content lies in.
    @ObservationIgnored weak var space: OrbitAskSpaceView?
    /// Puts the cursor in the message field.
    @ObservationIgnored var write: () -> Void = {}
    /// Says that a quote's words aren't there any more.
    @ObservationIgnored var lose: () -> Void = {}

    // MARK: - Actions - Chat

    func open(_ chatID: UUID?, in ask: AskSessionStore) {
        (self.ask, self.chatID) = (ask, chatID)
        clear()
        (comment, goal) = (nil, nil)
    }

    func add(_ text: OrbitAskTextView) { if !texts.contains(text) { texts.add(text) } }

    /// The texts of `source`'s part of its turn, as they are read.
    private func views(turnID: UUID, place: ChatQuote.Place) -> [OrbitAskTextView] {
        let shown = texts.allObjects.filter {
            $0.source?.turnID == turnID && $0.source?.place == place && $0.window != nil
        }
        let placed: [(view: OrbitAskTextView, place: CGRect)] = shown.map { ($0, $0.place) }
        return placed.sorted { one, other in
            abs(one.place.minY - other.place.minY) < 2
                ? one.place.minX < other.place.minX : one.place.minY < other.place.minY
        }.map(\.view)
    }

    private func views(with text: OrbitAskTextView) -> [OrbitAskTextView] {
        text.source.map { views(turnID: $0.turnID, place: $0.place) } ?? [text]
    }

    // MARK: - Actions - Selecting

    /// A selection starts in `text`, or is taken back there.
    func begin(in text: OrbitAskTextView?) {
        for other in texts.allObjects {
            other.layout.selected = nil
            if other !== text { other.deselect() }
        }
        origin = text
        if picked != nil { picked = nil }
        isAimed = false
    }

    func clear() { begin(in: nil) }

    /// Runs the selection that began in `text` on to `point`, in the window, over the texts between.
    func extend(from text: OrbitAskTextView, to point: CGPoint) {
        let views = views(with: text)
        guard let own = views.firstIndex(where: { $0 === text }), views.count > 1 else { return }
        for (index, view) in views.enumerated() where index != own {
            let (place, isBelow, length) = (view.place, index > own, view.storage.length)
            let isBeside = point.y >= place.minY && point.y < place.maxY
            let letter = isBeside ? view.letter(at: CGPoint(x: point.x - place.minX, y: point.y - place.minY)) : 0
            let isPast = isBeside ? false : isBelow ? point.y >= place.maxY : point.y < place.minY
            let range =
                isPast
                ? NSRange(location: 0, length: length)
                : !isBeside
                    ? nil
                    : isBelow
                        ? NSRange(location: 0, length: letter) : NSRange(location: letter, length: length - letter)
            view.layout.selected = range.flatMap { $0.length > 0 ? $0 : nil }
        }
    }

    /// Offers to quote what is selected, now that the person has let go.
    func settle(in text: OrbitAskTextView, isBackward: Bool) {
        origin = text
        let parts = selection(in: text)
        let last = isBackward ? parts.first : parts.last
        guard comment == nil, let space, let last,
            let end = (isBackward ? last.view.lines(of: last.range).first : last.view.lines(of: last.range).last)
        else {
            if picked != nil { picked = nil }
            return
        }
        let edge = CGRect(x: isBackward ? end.minX : end.maxX, y: end.minY, width: 0, height: end.height)
        let quote = quote(in: text)
        guard quote != nil || words(in: text).count > ChatQuote.maximumLength else {
            picked = nil
            return
        }
        picked = Picked(
            quote: quote,
            lines: parts.flatMap { part in part.view.lines(of: part.range).map { space.place(of: $0, in: part.view) } },
            end: space.place(of: edge, in: last.view), isBackward: isBackward, window: space.visibleRect)
    }

    func hideOffer() { picked = nil }

    /// Whether the window is the one in front, which a selection shows.
    func come(toFront isInFront: Bool) { for text in texts.allObjects { text.layout.isInFront = isInFront } }

    private func selection(in text: OrbitAskTextView) -> [(view: OrbitAskTextView, range: NSRange)] {
        views(with: text).compactMap { view in
            let range = view === text ? view.ownSelection : view.layout.selected
            return range.flatMap { $0.length > 0 ? (view, $0) : nil }
        }
    }

    /// What is selected, as another app takes it: one text after another, and a table's cells apart as a table's.
    func words(in text: OrbitAskTextView) -> String {
        var (words, row) = ("", CGRect.null)
        for part in selection(in: text) {
            let place = part.view.place
            if !words.isEmpty { words += abs(place.minY - row.minY) < 2 ? "\t" : "\n" }
            words += part.view.plainText(in: part.range)
            row = place
        }
        return words
    }

    // MARK: - Actions - Quoting

    private func quote(in text: OrbitAskTextView) -> ChatQuote? {
        let words = words(in: text)
        guard let source = text.source, words.count <= ChatQuote.maximumLength else { return nil }
        let views = views(with: text)
        let trace = OrbitAskTrace(views)
        return trace.range(of: views.map { $0 === text ? $0.ownSelection : $0.layout.selected }).flatMap {
            ChatQuote(
                words, at: $0, of: trace.units, turnID: source.turnID, place: source.place, prompt: source.prompt,
                step: source.step)
        }
    }

    func canQuote(in text: OrbitAskTextView) -> Bool { ask != nil && quote(in: text) != nil }

    /// Quotes what is selected in `text` in the message field, and asks what the person says about it where there is
    /// room to beside the words.
    func quote(from text: OrbitAskTextView) {
        settle(in: text, isBackward: picked?.isBackward ?? false)
        guard let ask, let quote = picked?.quote ?? quote(in: text) else { return }
        let place = picked
        clear()
        ask.setQuotes(ask.quotes(for: chatID) + [quote], for: chatID)
        guard let place else { return write() }
        comment = Comment(
            quoteID: quote.id, kept: "", words: "", place: place.end, isBackward: place.isBackward)
        mark(quote, 1)
    }

    func quote(_ picked: Picked) { if picked.quote != nil, let origin { quote(from: origin) } }

    func edit(_ quote: ChatQuote) {
        clear()
        comment = Comment(quoteID: quote.id, kept: quote.comment ?? "", words: quote.comment ?? "")
        mark(quote, 1)
    }

    /// Whether the comment on quote `id`, or on one just made, is open. Closing it any way but Cancel keeps it.
    func isCommenting(on id: UUID? = nil) -> Binding<Bool> {
        Binding(
            get: { [self] in comment.map { id == nil ? $0.place != nil : $0.place == nil && $0.quoteID == id } == true
            },
            set: { [self] in if !$0 { save() } })
    }

    /// Keeps what the person says about the quote, and sends the message when asked to.
    func save(sends: Bool = false) {
        guard let comment, let ask else { return }
        let words = comment.words.trimmingCharacters(in: .whitespacesAndNewlines)
        ask.setQuotes(
            ask.quotes(for: chatID).map {
                var quote = $0
                if quote.id == comment.quoteID { quote.comment = words.isEmpty ? nil : words }
                return quote
            }, for: chatID)
        close()
        if sends { self.sends += 1 } else { write() }
    }

    /// Closes the comment as it was, which takes a quote just made out again.
    func cancel() {
        guard let comment, let ask else { return }
        if comment.place != nil {
            ask.setQuotes(ask.quotes(for: chatID).filter { $0.id != comment.quoteID }, for: chatID)
        }
        close()
        write()
    }

    private func close() {
        comment = nil
        for text in texts.allObjects { text.layout.quoted = nil }
    }

    // MARK: - Actions - Going there

    func go(to quote: ChatQuote) {
        clear()
        goal = Goal(turnID: quote.turnID, quote: quote)
    }

    func go(to turnID: UUID) {
        clear()
        goal = Goal(turnID: turnID)
    }

    /// Where each of `turns` starts in the chat's content.
    func tops(of turns: [BrowserAskTurn]) -> [CGFloat] {
        guard let space else { return [] }
        var tops: [UUID: CGFloat] = [:]
        for text in texts.allObjects where text.window != nil {
            guard let id = text.source?.turnID else { continue }
            tops[id] = min(tops[id] ?? .infinity, space.place(of: text.bounds, in: text).minY - 12)
        }
        // A turn not laid out yet is above everything that is.
        return turns.map { tops[$0.id] ?? -.infinity }
    }

    /// Whether `quote` leads into the part `source` shows.
    func leads(to source: OrbitAskSource?) -> Bool {
        goal?.quote != nil && goal?.turnID == source?.turnID && goal?.quote?.place == source?.place
    }

    /// Brings the goal into view once its turn is laid out and what it is in has opened, and marks it for a moment.
    func arrive(at goal: Goal, animated: Bool) async {
        defer { if self.goal == goal { self.goal = nil } }
        var last: CGRect?
        for _ in 0..<100 {
            if let (view, line) = place(of: goal) {
                let place = view.place.offsetBy(dx: 0, dy: line.minY)
                if last.map({ abs($0.minY - place.minY) < 1 }) == true {
                    view.bring(line, below: goal.quote == nil ? Self.margin : nil, animated: animated)
                    if let quote = goal.quote { await pulse(quote, animated: animated) }
                    return
                }
                last = place
            }
            try? await Task.sleep(for: .milliseconds(30))
            guard !Task.isCancelled, self.goal == goal else { return }
        }
        if goal.quote != nil { lose() }
    }

    private func place(of goal: Goal) -> (view: OrbitAskTextView, line: CGRect)? {
        guard let quote = goal.quote else {
            let first = texts.allObjects.filter { $0.source?.turnID == goal.turnID && $0.window != nil }
                .min { $0.place.minY < $1.place.minY }
            return first.map { ($0, CGRect(x: 0, y: 0, width: 1, height: 1)) }
        }
        guard let part = parts(of: quote)?.first else { return nil }
        return part.view.lines(of: part.range, clipped: false).first.map { (part.view, $0) }
    }

    private func parts(of quote: ChatQuote) -> [(view: OrbitAskTextView, range: NSRange)]? {
        let trace = OrbitAskTrace(views(turnID: quote.turnID, place: quote.place))
        return quote.range(in: trace.units).map(trace.parts)
    }

    private func mark(_ quote: ChatQuote, _ strength: CGFloat) {
        for part in parts(of: quote) ?? [] { part.view.layout.quoted = (part.range, strength) }
    }

    private func pulse(_ quote: ChatQuote, animated: Bool) async {
        guard let parts = parts(of: quote) else { return }
        let (length, times, hold, fade) = Self.pulse
        let start = ContinuousClock.now
        while !Task.isCancelled {
            let time = (ContinuousClock.now - start) / .seconds(1)
            let rest = time - length * times - hold
            guard rest < fade else { break }
            let strength =
                !animated
                ? 1
                : rest > 0
                    ? 1 - rest / fade : time < length * times ? 0.6 - 0.4 * cos(2 * .pi * time / length) : 1
            for part in parts { part.view.layout.quoted = (part.range, strength) }
            try? await Task.sleep(for: .milliseconds(16))
        }
        for part in parts { part.view.layout.quoted = nil }
    }
}
