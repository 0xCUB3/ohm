import Observation
import SwiftUI

/// Which turns of a chat are laid out for real, and what the person opened in them. A turn away from the screen is an
/// empty place as tall as the turn was, so a chat of any length scrolls as a short one does.
@MainActor
@Observable
final class OrbitAskTurnPlaces {
    // MARK: - Types

    /// One turn's place, which only that turn's view reads.
    @MainActor
    @Observable
    final class Slot {
        fileprivate(set) var isReal = false
        /// How tall the turn is, or was when it was last there.
        @ObservationIgnored fileprivate var height: CGFloat
        /// Whether nobody has seen the turn yet, so its height is only a guess, and gives way to what is known.
        @ObservationIgnored fileprivate var isGuess = true
        /// What the turn's text alone says about its height.
        @ObservationIgnored fileprivate let estimate: CGFloat
        @ObservationIgnored fileprivate(set) var top: CGFloat = 0
        /// Whether what changes its height next is above the window.
        @ObservationIgnored fileprivate var growsAbove = false

        fileprivate init(estimate: CGFloat) { (self.estimate, height) = (estimate, estimate) }

        fileprivate func lies(in range: ClosedRange<CGFloat>) -> Bool {
            top <= range.upperBound && top + height >= range.lowerBound
        }
    }

    // MARK: - Static Variables

    /// How far past the window turns are laid out, in windows: as it moves, and once it rests.
    private static let (reach, ahead): (CGFloat, CGFloat) = (1.5, 3)
    /// How far they stay once it rests, and at the most.
    private static let (keep, most): (CGFloat, CGFloat) = (4, 8)
    /// The least a guess gives way to.
    private static let least: CGFloat = 80

    // MARK: - Variables

    /// What the person opened, by turn and part. It outlives the views, which come and go.
    private var opened: Set<String> = []
    @ObservationIgnored private var slots: [UUID: Slot] = [:]
    @ObservationIgnored private var order: [UUID] = []
    /// The turn the chat is on its way to, which is laid out wherever it is.
    @ObservationIgnored private var goal: UUID?
    /// Where the window starts.
    @ObservationIgnored private var offset: CGFloat = 0
    @ObservationIgnored private var width: CGFloat = 0
    /// How far everything on show had to move, once no guess above was left to take it.
    @ObservationIgnored private var shift: CGFloat = 0
    @ObservationIgnored private var resting: Task<Void, Never>?

    // MARK: - Actions - Opening

    func isOpen(_ part: String, of turn: UUID?) -> Bool { opened.contains("\(turn?.uuidString ?? "") \(part)") }

    func setOpen(_ part: String, of turn: UUID?, _ isOpen: Bool = true) {
        let key = "\(turn?.uuidString ?? "") \(part)"
        if isOpen { opened.insert(key) } else { opened.remove(key) }
    }

    func toggle(_ part: String, of turn: UUID?) { setOpen(part, of: turn, !isOpen(part, of: turn)) }

    // MARK: - Actions - Turns

    func slot(of id: UUID) -> Slot {
        if let slot = slots[id] { return slot }
        let slot = Slot(estimate: 640)
        slots[id] = slot
        return slot
    }

    /// Takes the chat's turns, the last of which are where it opens.
    func show(_ turns: [BrowserAskTurn]) {
        guard turns.count != order.count || turns.last?.id != order.last || turns.first?.id != order.first else {
            return
        }
        let isOpening = order.isEmpty || !turns.contains { $0.id == order[0] }
        if isOpening { (slots, goal, shift, width) = ([:], nil, 0, 0) }
        order = turns.map(\.id)
        for turn in turns where slots[turn.id] == nil { slots[turn.id] = Slot(estimate: Self.estimate(of: turn)) }
        for id in order.suffix(isOpening ? 3 : 1) { slot(of: id).isReal = true }
    }

    /// About how tall `turn` is: its lines as they wrap, and what stands around them.
    private static func estimate(of turn: BrowserAskTurn) -> CGFloat {
        var (lines, length) = (0, 0)
        for byte in turn.reply.utf8 {
            if byte == 0x0A { (lines, length) = (lines + 1 + length / 100, 0) } else { length += 1 }
        }
        return 190 + CGFloat(lines + 1 + length / 100) * 21
    }

    var tops: [CGFloat] { order.map { slot(of: $0).top } }

    /// Lays out turn `id` and those around it, wherever the chat is.
    func reach(_ id: UUID) {
        goal = id
        guard let index = order.firstIndex(of: id) else { return }
        for near in max(0, index - 1)...min(order.count - 1, index + 1) { slot(of: order[near]).isReal = true }
    }

    var isLeaving: Bool { goal != nil }

    /// The person moved the chat themselves, or it got there.
    func arrive() { goal = nil }

    /// Takes in where the chat is, and lays out what comes near. What isn't seen yet comes one turn at a time, so no
    /// frame waits for several.
    func look(offset: CGFloat, room: CGFloat) {
        self.offset = offset
        guard room > 0 else { return }
        let (near, seen) = (range(Self.reach, room), range(0.25, room))
        var isBusy = false
        for id in order {
            let slot = slot(of: id)
            if !slot.isReal, slot.lies(in: seen) || (slot.lies(in: near) && !isBusy) {
                (slot.isReal, isBusy) = (true, true)
            }
        }
        letGo(past: Self.most, room)?.isReal = false
        rest(room)
    }

    private func range(_ reach: CGFloat, _ room: CGFloat) -> ClosedRange<CGFloat> {
        (offset - reach * room)...(offset + (1 + reach) * room)
    }

    /// A turn that is there and farther off than `reach`. The last stays, since it may be growing, and is where the
    /// person comes back to.
    private func letGo(past reach: CGFloat, _ room: CGFloat) -> Slot? {
        let kept = range(reach, room)
        return goal != nil ? nil : order.dropLast().lazy.map(slot).first { $0.isReal && !$0.lies(in: kept) }
    }

    /// Lays out what is a little farther once the chat rests, nearest first, and then lets go of what is far off. So it
    /// is there already when the person goes on, and hardly a frame that moves has to wait for either.
    private func rest(_ room: CGFloat) {
        resting?.cancel()
        resting = Task { [weak self] in
            var wait = Duration.milliseconds(150)
            while (try? await Task.sleep(for: wait)) != nil, let self {
                let ahead = range(Self.ahead, room)
                let next = order.map(slot).filter { !$0.isReal && $0.lies(in: ahead) }
                    .min { abs($0.top - self.offset) < abs($1.top - self.offset) }
                guard let turn = next ?? letGo(past: Self.keep, room) else { return }
                turn.isReal.toggle()
                wait = .milliseconds(60)
            }
        }
    }

    // MARK: - Actions - Layout

    /// Something in turn `id` that starts above the window is about to get another height by itself.
    func growsAbove(_ id: UUID?) { if let id { slots[id]?.growsAbove = true } }

    /// Where each of the turns goes, `width` wide, given how tall each that is there is by now. What is on show stays
    /// where it is: a turn above it that turns out taller takes the room from those above it nobody has seen.
    fileprivate func arrange(_ measured: [(id: UUID, height: CGFloat?)], width: CGFloat, spacing: CGFloat) -> [CGFloat]
    {
        var (top, owed, highest): (CGFloat, CGFloat, Int?) = (0, 0, nil)
        // Where they were, which says what is above the window.
        for (index, turn) in measured.enumerated() {
            let slot = slot(of: turn.id)
            defer { top += slot.height + spacing }
            guard let height = turn.height, height != slot.height || slot.isGuess else { continue }
            let isAbove = top + slot.height <= offset || ((slot.isGuess || slot.growsAbove) && top < offset)
            slot.growsAbove = false
            if isAbove, self.width > 0 {
                owed += height - slot.height
                highest = highest ?? index
            }
            (slot.height, slot.isGuess) = (height, false)
        }
        if self.width == 0 { improveGuesses() }
        self.width = width
        if let highest, owed != 0 {
            let guesses = measured[..<highest].map { slot(of: $0.id) }.filter(\.isGuess)
            for (index, slot) in guesses.enumerated() {
                let height = max(Self.least, slot.height - owed / CGFloat(guesses.count - index))
                owed -= slot.height - height
                slot.height = height
            }
            shift += owed
        }
        top = 0
        return measured.map { turn in
            let slot = slot(of: turn.id)
            slot.top = top
            top += slot.height + spacing
            return slot.height
        }
    }

    /// Sets the guesses by how tall the turns seen so far are for their text. It is done as the chat opens, at its end.
    private func improveGuesses() {
        let known = slots.values.filter { !$0.isGuess }
        let estimates = known.reduce(0) { $0 + $1.estimate }
        guard estimates > 0 else { return }
        let ratio = known.reduce(0) { $0 + $1.height } / estimates
        for slot in slots.values where slot.isGuess { slot.height = max(Self.least, slot.estimate * ratio) }
    }

    /// How far what is on show moved since this was last asked.
    func takeShift() -> CGFloat {
        defer { shift = 0 }
        return shift
    }
}

extension EnvironmentValues {
    @Entry var orbitAskPlaces: OrbitAskTurnPlaces?
}

/// A chat's turns, one below another. Only those near the window are there.
struct OrbitAskTurns<Row: View, Footer: View>: View {
    // MARK: - Variables

    let turns: [BrowserAskTurn]
    let places: OrbitAskTurnPlaces
    let spacing: CGFloat
    @ViewBuilder let row: (Int, BrowserAskTurn) -> Row
    /// What stands below the last turn.
    @ViewBuilder let footer: Footer

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            let _ = places.show(turns)
            OrbitAskTurnLayout(places: places, spacing: spacing) {
                ForEach(Array(turns.enumerated()), id: \.element.id) { index, turn in
                    let slot = places.slot(of: turn.id)
                    OrbitAskTurnSlot(slot: slot, id: turn.id) { row(index, turn) }
                        .id(turn.id)
                }
            }
            footer
        }
        .environment(\.orbitAskPlaces, places)
    }
}

private struct OrbitAskTurnSlot<Row: View>: View {
    let slot: OrbitAskTurnPlaces.Slot
    let id: UUID
    @ViewBuilder let row: () -> Row

    var body: some View {
        Group {
            if slot.isReal { row().frame(maxWidth: .infinity, alignment: .leading) } else { Color.clear }
        }
        .layoutValue(key: OrbitAskTurnLayout.TurnKey.self, value: .init(id: id, isReal: slot.isReal))
    }
}

private struct OrbitAskTurnLayout: Layout {
    // MARK: - Types

    struct TurnKey: LayoutValueKey {
        struct Turn {
            let id: UUID
            let isReal: Bool
        }
        static let defaultValue: Turn? = nil
    }

    struct Cache {
        var width: CGFloat = -1
        var heights: [CGFloat] = []
    }

    // MARK: - Variables

    let places: OrbitAskTurnPlaces
    let spacing: CGFloat

    // MARK: - Actions - Layout

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width ?? 0
        guard width > 0, width.isFinite else { return CGSize(width: max(width, 0), height: 0) }
        let heights = arrange(subviews, in: width)
        cache = Cache(width: width, heights: heights)
        return CGSize(
            width: width, height: heights.reduce(0, +) + spacing * CGFloat(max(0, heights.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let heights =
            cache.width == bounds.width && cache.heights.count == subviews.count
            ? cache.heights : arrange(subviews, in: bounds.width)
        var top = bounds.minY
        for (subview, height) in zip(subviews, heights) {
            subview.place(
                at: CGPoint(x: bounds.minX, y: top), anchor: .topLeading,
                proposal: ProposedViewSize(width: bounds.width, height: height))
            top += height + spacing
        }
    }

    private func arrange(_ subviews: Subviews, in width: CGFloat) -> [CGFloat] {
        let measured = subviews.map { subview -> (id: UUID, height: CGFloat?) in
            guard let turn = subview[TurnKey.self] else { return (UUID(), 0) }
            let size = turn.isReal ? subview.sizeThatFits(ProposedViewSize(width: width, height: nil)) : nil
            return (turn.id, size?.height)
        }
        return MainActor.assumeIsolated { places.arrange(measured, width: width, spacing: spacing) }
    }
}
