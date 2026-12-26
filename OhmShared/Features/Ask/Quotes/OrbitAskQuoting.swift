import Observation
import OhmCore
import SwiftUI

/// The part of a turn a text view displays.
struct OrbitAskSource: Hashable {
    let turnID: UUID
    let place: ChatQuote.Place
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

/// Manages text selection, quote creation, quote comments, and jump-to-quote state within one chat.
@MainActor
@Observable
final class OrbitAskQuoting {
    // MARK: - Types

    /// Selected content positioned in the chat's content coordinates.
    struct Picked: Equatable {
        /// Nil when the selection exceeds `ChatQuote.maximumLength`.
        let quote: ChatQuote?
        let lines: [CGRect]
        /// Pointer release edge, matching its line height.
        let end: CGRect
        let isBackward: Bool
        let window: CGRect
    }

    struct Goal: Equatable {
        let turnID: UUID
        var quote: ChatQuote?
    }

    struct Comment: Equatable {
        let quoteID: UUID
        let kept: String
        var words: String
        /// New quotes are removed if their comment is canceled; the offer remains anchored until then.
        var isNew = false
    }

    // MARK: - Static Variables

    private static let margin: CGFloat = 36
    private static let pulse: (length: Double, times: Double, hold: Double, fade: Double) = (0.65, 1.5, 1.575, 0.45)

    // MARK: - Variables

    private(set) var picked: Picked?
    var comment: Comment?
    private(set) var goal: Goal?
    private(set) var sends = 0
    var isAimed = false

    @ObservationIgnored private weak var ask: AskSessionStore?
    @ObservationIgnored private var chatID: UUID?
    @ObservationIgnored private let texts = NSHashTable<OrbitAskTextView>.weakObjects()
    @ObservationIgnored private weak var origin: OrbitAskTextView?
    @ObservationIgnored weak var space: OrbitAskSpaceView?
    private(set) var writes = 0
    private(set) var losses = 0

    // MARK: - Actions - Chat

    func open(_ chatID: UUID?, in ask: AskSessionStore) {
        (self.ask, self.chatID) = (ask, chatID)
        clear()
        (comment, goal) = (nil, nil)
    }
    func add(_ text: OrbitAskTextView) { if !texts.contains(text) { texts.add(text) } }
    private func views(turnID: UUID, place: ChatQuote.Place) -> [OrbitAskTextView] {
        let placed: [(view: OrbitAskTextView, place: CGRect)] = texts.allObjects.compactMap {
            guard $0.source?.turnID == turnID, $0.source?.place == place, $0.window != nil else { return nil }
            return ($0, $0.place)
        }
        return placed.sorted {
            abs($0.place.minY - $1.place.minY) < 2 ? $0.place.minX < $1.place.minX : $0.place.minY < $1.place.minY
        }.map(\.view)
    }
    private func views(with text: OrbitAskTextView) -> [OrbitAskTextView] {
        text.source.map { views(turnID: $0.turnID, place: $0.place) } ?? [text]
    }

    // MARK: - Actions - Selecting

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
    /// Keeps an active comment or clears the selection when pressing elsewhere.
    func leave() { if comment == nil { clear() } else { save() } }

    /// Extends the selection from `text` to window-space `point` across sibling text views.
    func extend(from text: OrbitAskTextView, to point: CGPoint) {
        let siblings = views(with: text)
        guard let own = siblings.firstIndex(where: { $0 === text }), siblings.count > 1 else { return }
        for (index, view) in siblings.enumerated() where index != own {
            let (place, isBelow, length) = (view.place, index > own, view.storage.length)
            let isBeside = point.y >= place.minY && point.y < place.maxY
            let isPast = !isBeside && (isBelow ? point.y >= place.maxY : point.y < place.minY)
            let range: NSRange?
            if isPast {
                range = NSRange(location: 0, length: length)
            } else if isBeside {
                let letter = view.letter(at: CGPoint(x: point.x - place.minX, y: point.y - place.minY))
                range =
                    isBelow ? NSRange(location: 0, length: letter) : NSRange(location: letter, length: length - letter)
            } else {
                range = nil
            }
            view.layout.selected = range.flatMap { $0.length > 0 ? $0 : nil }
        }
    }

    /// Offers to quote the finalized selection after pointer release.
    func settle(in text: OrbitAskTextView, isBackward: Bool) {
        origin = text
        let siblings = views(with: text)
        let parts = selection(in: text, views: siblings)
        let last = isBackward ? parts.first : parts.last
        guard comment == nil, let space, let last,
            let end = (isBackward ? last.view.lines(of: last.range).first : last.view.lines(of: last.range).last)
        else {
            if picked != nil { picked = nil }
            return
        }
        let textWords = words(from: parts)
        let quote = makeQuote(in: text, views: siblings, words: textWords)
        guard quote != nil || textWords.count > ChatQuote.maximumLength else {
            picked = nil
            return
        }
        let edge = CGRect(x: isBackward ? end.minX : end.maxX, y: end.minY, width: 0, height: end.height)
        picked = Picked(
            quote: quote,
            lines: parts.flatMap { part in part.view.lines(of: part.range).map { space.place(of: $0, in: part.view) } },
            end: space.place(of: edge, in: last.view), isBackward: isBackward, window: space.visibleRect)
    }

    func hideOffer() { picked = nil }
    func come(toFront isInFront: Bool) { for text in texts.allObjects { text.layout.isInFront = isInFront } }

    private func selection(
        in text: OrbitAskTextView, views: [OrbitAskTextView]
    ) -> [(view: OrbitAskTextView, range: NSRange)] {
        views.compactMap { view in
            (view === text ? view.ownSelection : view.layout.selected).flatMap { $0.length > 0 ? (view, $0) : nil }
        }
    }

    /// Joins selected fragments with tabs across same-row table cells and newlines across rows.
    func words(in text: OrbitAskTextView) -> String { words(from: selection(in: text, views: views(with: text))) }

    /// Joins selected fragments with Super Copy applied to each cell for pasteboard output.
    func copiedWords(in text: OrbitAskTextView) -> String {
        words(from: selection(in: text, views: views(with: text)), sanitized: true)
    }

    private func words(from parts: [(view: OrbitAskTextView, range: NSRange)], sanitized: Bool = false) -> String {
        var (text, row) = ("", CGRect.null)
        for part in parts {
            let place = part.view.place
            if !text.isEmpty { text += abs(place.minY - row.minY) < 2 ? "\t" : "\n" }
            text += sanitized ? part.view.sanitizedPlainText(in: part.range) : part.view.plainText(in: part.range)
            row = place
        }
        return text
    }

    // MARK: - Actions - Quoting

    private func quote(in text: OrbitAskTextView) -> ChatQuote? {
        let siblings = views(with: text)
        return makeQuote(in: text, views: siblings, words: words(from: selection(in: text, views: siblings)))
    }

    private func makeQuote(in text: OrbitAskTextView, views: [OrbitAskTextView], words: String) -> ChatQuote? {
        guard let source = text.source, words.count <= ChatQuote.maximumLength else { return nil }
        let trace = OrbitAskTrace(views)
        return trace.range(of: views.map { $0 === text ? $0.ownSelection : $0.layout.selected }).flatMap {
            ChatQuote(
                words, at: $0, of: trace.units, turnID: source.turnID, place: source.place, prompt: source.prompt,
                step: source.step)
        }
    }

    func canQuote(in text: OrbitAskTextView) -> Bool { ask != nil && quote(in: text) != nil }

    func quote(from text: OrbitAskTextView) {
        settle(in: text, isBackward: picked?.isBackward ?? false)
        guard let ask, let quote = picked?.quote ?? quote(in: text) else { return }
        let offer = picked
        clear()
        ask.setQuotes(ask.quotes(for: chatID) + [quote], for: chatID)
        guard let offer else {
            writes += 1
            return
        }
        picked = offer
        comment = Comment(quoteID: quote.id, kept: "", words: "", isNew: true)
        mark(quote, 1)
    }

    func quote(_ picked: Picked) { if picked.quote != nil, let origin { quote(from: origin) } }

    func edit(_ quote: ChatQuote) {
        clear()
        comment = Comment(quoteID: quote.id, kept: quote.comment ?? "", words: quote.comment ?? "")
        mark(quote, 1)
    }

    /// Binding for whether the comment editor for `id` (or a newly created quote when nil) is open.
    func isCommenting(on id: UUID? = nil) -> Binding<Bool> {
        Binding(
            get: { [self] in comment.map { id == nil ? $0.isNew : !$0.isNew && $0.quoteID == id } == true },
            set: { [self] in if !$0 { save() } })
    }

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
        if sends { self.sends += 1 } else { writes += 1 }
    }

    func cancel() {
        guard let comment, let ask else { return }
        if comment.isNew { ask.setQuotes(ask.quotes(for: chatID).filter { $0.id != comment.quoteID }, for: chatID) }
        close()
        writes += 1
    }

    private func close() {
        (comment, picked) = (nil, nil)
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
    func leads(to source: OrbitAskSource?) -> Bool {
        goal?.quote != nil && goal?.turnID == source?.turnID && goal?.quote?.place == source?.place
    }

    /// Scrolls to `goal` once layout stabilizes and pulses it when targeting a quote.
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
        if goal.quote != nil { losses += 1 }
    }

    private func place(of goal: Goal) -> (view: OrbitAskTextView, line: CGRect)? {
        guard let quote = goal.quote else {
            return texts.allObjects.filter { $0.source?.turnID == goal.turnID && $0.window != nil }
                .min { $0.place.minY < $1.place.minY }
                .map { ($0, CGRect(x: 0, y: 0, width: 1, height: 1)) }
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
