import Observation
import SwiftUI

/// Which turns of a chat are laid out for real, and what the person opened in them. A turn away from the screen is an
/// empty place as tall as the turn was, so a chat of any length scrolls as a short one does.
@MainActor
@Observable
final class OrbitAskTurnPlaces {
    // MARK: - Types

    private struct PartKey: Hashable {
        let turn: UUID?
        let part: String
    }

    /// One turn's place, which only that turn's view reads.
    @MainActor
    @Observable
    final class Slot {
        fileprivate(set) var isReal = false
        /// How tall the turn is, or was when it was last there.
        @ObservationIgnored fileprivate var height: CGFloat
        @ObservationIgnored fileprivate var isGuess = true
        @ObservationIgnored fileprivate let estimate: CGFloat
        @ObservationIgnored fileprivate(set) var top: CGFloat = 0
        @ObservationIgnored fileprivate var growsAbove = false

        fileprivate init(estimate: CGFloat) { (self.estimate, height) = (estimate, estimate) }
        fileprivate func lies(in range: ClosedRange<CGFloat>) -> Bool {
            top <= range.upperBound && top + height >= range.lowerBound
        }
    }

    // MARK: - Static Variables

    private static let (reach, ahead, keep): (CGFloat, CGFloat, CGFloat) = (2, 4, 8)
    private static let keepRealized = 24
    static let tailWindowThreshold = 24
    static let initialTailCount = 18
    static let loadMoreChunk = 24
    private static let least: CGFloat = 80
    private static let restDelay: Duration = .milliseconds(350)
    private static let restStep: Duration = .milliseconds(120)

    // MARK: - Variables

    private var opened: Set<PartKey> = []
    private var tailLimit: Int?
    @ObservationIgnored private var slots: [UUID: Slot] = [:]
    @ObservationIgnored private var pendingSlots: [UUID: Slot] = [:]
    @ObservationIgnored private var order: [UUID] = []
    @ObservationIgnored private var knownIDs: Set<UUID> = []
    @ObservationIgnored private var pendingPrependIDs: [UUID] = []
    @ObservationIgnored private var lastStartIndex = 0
    @ObservationIgnored private(set) var topsRevision = 0
    @ObservationIgnored private var goal: UUID?
    @ObservationIgnored private var offset: CGFloat = 0
    @ObservationIgnored private var width: CGFloat = 0
    @ObservationIgnored private var shift: CGFloat = 0
    @ObservationIgnored private var resting: Task<Void, Never>?
    @ObservationIgnored private var lastLookTime: ContinuousClock.Instant = .now
    @ObservationIgnored private var lastRoom: CGFloat = 0

    // MARK: - Actions - Opening

    func isOpen(_ part: String, of turn: UUID?) -> Bool { opened.contains(PartKey(turn: turn, part: part)) }

    func setOpen(_ part: String, of turn: UUID?, _ isOpen: Bool = true) {
        let key = PartKey(turn: turn, part: part)
        if isOpen { opened.insert(key) } else { opened.remove(key) }
    }

    func toggle(_ part: String, of turn: UUID?) { setOpen(part, of: turn, !isOpen(part, of: turn)) }

    // MARK: - Actions - Turns

    func slot(of id: UUID) -> Slot {
        if let slot = slots[id] ?? pendingSlots[id] { return slot }
        let slot = Slot(estimate: 640)
        slots[id] = slot
        return slot
    }

    /// Returns a slot without mutating an observed `Slot`; new-thread slots wait in `pendingSlots` for `sync(_:)`.
    func displaySlot(for turn: BrowserAskTurn, initiallyReal: Bool, isNewThread: Bool) -> Slot {
        if let slot = isNewThread ? pendingSlots[turn.id] : slots[turn.id] { return slot }
        let slot = Slot(estimate: Self.estimate(of: turn))
        slot.isReal = initiallyReal
        if isNewThread { pendingSlots[turn.id] = slot } else { slots[turn.id] = slot }
        return slot
    }

    func isNewThread(_ turns: [BrowserAskTurn]) -> Bool {
        guard let first = order.first else { return !turns.isEmpty }
        return !turns.contains { $0.id == first }
    }

    func visibleStartIndex(for turns: [BrowserAskTurn]) -> Int {
        guard turns.count > Self.tailWindowThreshold else { return 0 }
        return max(0, turns.count - (isNewThread(turns) ? Self.initialTailCount : (tailLimit ?? turns.count)))
    }

    private var tailStart: Int {
        guard order.count > Self.tailWindowThreshold else { return 0 }
        return max(0, order.count - min(order.count, tailLimit ?? Self.initialTailCount))
    }

    /// Takes the chat's turns, updating slot bookkeeping outside `body`.
    func sync(_ turns: [BrowserAskTurn]) {
        guard turns.count != order.count || turns.last?.id != order.last || turns.first?.id != order.first else {
            return
        }
        let opening = isNewThread(turns)
        let nextOrder = turns.map(\.id)
        if opening {
            resting?.cancel()
            (resting, knownIDs, goal, shift, width, offset) = (nil, [], nil, 0, 0, 0)
            pendingPrependIDs.removeAll(keepingCapacity: true)
            let turnIDs = Set(nextOrder)
            slots.removeAll(keepingCapacity: true)
            for (id, slot) in pendingSlots where turnIDs.contains(id) { slots[id] = slot }
            pendingSlots.removeAll(keepingCapacity: true)
            let nextLimit: Int? = turns.count > Self.tailWindowThreshold ? Self.initialTailCount : nil
            if tailLimit != nextLimit { tailLimit = nextLimit }
        } else {
            pendingSlots.removeAll(keepingCapacity: true)
            if turns.count > order.count {
                if let limit = tailLimit {
                    tailLimit = min(turns.count, limit + (turns.count - order.count))
                } else if turns.count > Self.tailWindowThreshold {
                    tailLimit = turns.count
                }
            }
        }
        order = nextOrder
        for turn in turns where slots[turn.id] == nil { slots[turn.id] = Slot(estimate: Self.estimate(of: turn)) }
        let start = tailStart
        if !opening, start < lastStartIndex {
            for id in order[start..<lastStartIndex] where !knownIDs.contains(id) { pendingPrependIDs.append(id) }
        }
        lastStartIndex = start
        realize(order.suffix(opening ? 3 : 1))
        topsRevision &+= 1
    }

    func loadEarlierTurns() {
        let currentStart = tailStart
        if currentStart > 0 { expandTail(to: max(0, currentStart - Self.loadMoreChunk)) }
    }

    func loadEarlierIfNeeded(nearTopOffset: CGFloat, isUserScrolling: Bool) {
        guard isUserScrolling, nearTopOffset < 120, tailStart > 0, pendingPrependIDs.isEmpty else { return }
        loadEarlierTurns()
    }

    private func expandTail(to nextStart: Int) {
        let currentStart = tailStart
        guard nextStart < currentStart else { return }
        pendingPrependIDs.append(contentsOf: order[nextStart..<currentStart])
        lastStartIndex = nextStart
        tailLimit = order.count - nextStart
        topsRevision &+= 1
    }

    private func realize(_ ids: ArraySlice<UUID>) {
        for id in ids {
            let slot = slot(of: id)
            if !slot.isReal { slot.isReal = true }
        }
    }

    private static func estimate(of turn: BrowserAskTurn) -> CGFloat {
        var (lines, length) = (0, 0)
        for byte in turn.reply.utf8 {
            if byte == 0x0A { (lines, length) = (lines + 1 + length / 100, 0) } else { length += 1 }
        }
        return 190 + CGFloat(lines + 1 + length / 100) * 21
    }

    func visibleTops() -> (startIndex: Int, tops: [CGFloat]) {
        guard !order.isEmpty else { return (0, []) }
        let start = tailStart
        return (start, order[start...].map { slot(of: $0).top })
    }

    func reach(_ id: UUID) {
        goal = id
        guard let index = order.firstIndex(of: id) else { return }
        expandTail(to: max(0, index - 2))
        realize(order[max(0, index - 1)...min(order.count - 1, index + 1)])
    }

    var isLeaving: Bool { goal != nil }
    func arrive() { goal = nil }

    /// Realizes turns near the viewport without evicting mid-flick so scrolling avoids `NSTextView` teardown stalls.
    func look(offset: CGFloat, room: CGFloat) {
        (self.offset, lastRoom, lastLookTime) = (offset, room, .now)
        guard room > 0 else { return }
        let (near, seen) = (range(Self.reach, room), range(0.25, room))
        var isBusy = false
        for id in order[tailStart...] {
            let slot = slot(of: id)
            if !slot.isReal, slot.lies(in: seen) || (slot.lies(in: near) && !isBusy) {
                (slot.isReal, isBusy) = (true, true)
            }
        }
        scheduleRest()
    }

    private func range(_ reach: CGFloat, _ room: CGFloat) -> ClosedRange<CGFloat> {
        (offset - reach * room)...(offset + (1 + reach) * room)
    }

    /// Returns one evictable turn past `reach`, never touching the last turn or dropping below `keepRealized`.
    private func letGo(past reach: CGFloat, _ room: CGFloat) -> Slot? {
        let start = tailStart
        guard goal == nil, order.count - start > Self.keepRealized else { return nil }
        let kept = range(reach, room)
        let lastIndex = order.count - 1
        var (realCount, candidate): (Int, Slot?) = (0, nil)
        for index in start..<order.count {
            let slot = slot(of: order[index])
            guard slot.isReal else { continue }
            realCount += 1
            if candidate == nil, index < lastIndex, !slot.lies(in: kept) { candidate = slot }
        }
        return realCount > Self.keepRealized ? candidate : nil
    }

    private func scheduleRest() {
        guard resting == nil else { return }
        resting = Task { [weak self] in
            while let self, !Task.isCancelled {
                let elapsed = self.lastLookTime.duration(to: .now)
                if elapsed < Self.restDelay {
                    guard (try? await Task.sleep(for: Self.restDelay - elapsed)) != nil else { break }
                    continue
                }
                let room = self.lastRoom
                guard room > 0 else { break }
                let ahead = self.range(Self.ahead, room)
                var (next, bestDistance): (Slot?, CGFloat) = (nil, .infinity)
                for id in self.order[self.tailStart...] {
                    let slot = self.slot(of: id)
                    let distance = abs(slot.top - self.offset)
                    if !slot.isReal, slot.lies(in: ahead), distance < bestDistance {
                        (next, bestDistance) = (slot, distance)
                    }
                }
                if let turn = next ?? self.letGo(past: Self.keep, room) {
                    turn.isReal.toggle()
                    guard (try? await Task.sleep(for: Self.restStep)) != nil else { break }
                } else {
                    break
                }
            }
            self?.resting = nil
        }
    }

    // MARK: - Actions - Layout

    func growsAbove(_ id: UUID?) { if let id { slots[id]?.growsAbove = true } }

    /// Measures turns at `width`, shifting unseen guesses above the viewport so visible turns stay pinned.
    func arrange(_ measured: [(id: UUID, height: CGFloat?)], width: CGFloat, spacing: CGFloat) -> [CGFloat] {
        var (top, owed, highest, changed): (CGFloat, CGFloat, Int?, Bool) = (0, 0, nil, false)
        for (index, turn) in measured.enumerated() {
            let slot = slot(of: turn.id)
            defer { top += slot.height + spacing }
            guard let height = turn.height, height != slot.height || slot.isGuess else { continue }
            let isAbove = top + slot.height <= offset || ((slot.isGuess || slot.growsAbove) && top < offset)
            slot.growsAbove = false
            if isAbove, self.width > 0 { (owed, highest) = (owed + height - slot.height, highest ?? index) }
            (slot.height, slot.isGuess) = (height, false)
        }
        if self.width == 0 { improveGuesses() }
        self.width = width
        if let highest, owed != 0 {
            var remaining = 0
            for turn in measured[..<highest] where slot(of: turn.id).isGuess { remaining += 1 }
            for turn in measured[..<highest] where remaining > 0 {
                let slot = slot(of: turn.id)
                guard slot.isGuess else { continue }
                let height = max(Self.least, slot.height - owed / CGFloat(remaining))
                remaining -= 1
                owed -= slot.height - height
                slot.height = height
            }
            shift += owed
        }
        if !pendingPrependIDs.isEmpty {
            let prepended = Set(pendingPrependIDs)
            pendingPrependIDs.removeAll(keepingCapacity: true)
            for turn in measured where prepended.contains(turn.id) { shift += slot(of: turn.id).height + spacing }
        }
        top = 0
        var heights: [CGFloat] = []
        heights.reserveCapacity(measured.count)
        for turn in measured {
            let slot = slot(of: turn.id)
            knownIDs.insert(turn.id)
            if slot.top != top { (slot.top, changed) = (top, true) }
            heights.append(slot.height)
            top += slot.height + spacing
        }
        if changed { topsRevision &+= 1 }
        return heights
    }

    private func improveGuesses() {
        var (knownHeight, estimates): (CGFloat, CGFloat) = (0, 0)
        for slot in slots.values where !slot.isGuess {
            knownHeight += slot.height
            estimates += slot.estimate
        }
        guard estimates > 0 else { return }
        let ratio = knownHeight / estimates
        for slot in slots.values where slot.isGuess {
            let height = max(Self.least, slot.estimate * ratio)
            slot.height = height
        }
    }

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
    // MARK: - Types

    private struct SyncKey: Equatable {
        let count: Int
        let firstID: UUID?
        let lastID: UUID?
    }

    // MARK: - Variables

    let turns: [BrowserAskTurn]
    let places: OrbitAskTurnPlaces
    let spacing: CGFloat
    @ViewBuilder let row: (Int, BrowserAskTurn) -> Row
    /// What stands below the last turn.
    @ViewBuilder let footer: Footer

    private var syncKey: SyncKey {
        SyncKey(count: turns.count, firstID: turns.first?.id, lastID: turns.last?.id)
    }

    // MARK: - Body

    var body: some View {
        let isNew = places.isNewThread(turns)
        let start = places.visibleStartIndex(for: turns)
        VStack(alignment: .leading, spacing: spacing) {
            if start > 0 {
                Button {
                    places.loadEarlierTurns()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up").font(.system(size: 11, weight: .medium))
                        Text("Load earlier messages")
                        Text(start, format: .number).monospacedDigit().foregroundStyle(.tertiary)
                    }
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    .padding(.vertical, 6).frame(maxWidth: .infinity).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityIdentifier("orbit-ask-load-earlier")
            }
            OrbitAskTurnLayout(places: places, spacing: spacing) {
                ForEach(IndexedTurns(base: turns[start...]), id: \.turn.id) { index, turn in
                    let slot = places.displaySlot(
                        for: turn, initiallyReal: index >= turns.count - 3, isNewThread: isNew)
                    OrbitAskTurnSlot(slot: slot, id: turn.id) { row(index, turn) }.id(turn.id)
                }
            }
            footer
        }
        .onChange(of: syncKey, initial: true) { places.sync(turns) }
        .environment(\.orbitAskPlaces, places)
    }
}

private struct IndexedTurns: RandomAccessCollection {
    let base: ArraySlice<BrowserAskTurn>
    var startIndex: Int { base.startIndex }
    var endIndex: Int { base.endIndex }
    subscript(position: Int) -> (index: Int, turn: BrowserAskTurn) { (position, base[position]) }
}

private struct OrbitAskTurnSlot<Row: View>: View {
    let slot: OrbitAskTurnPlaces.Slot
    let id: UUID
    @ViewBuilder let row: () -> Row

    var body: some View {
        Group {
            if slot.isReal { row().frame(maxWidth: .infinity, alignment: .leading) } else { Color.clear }
        }
        .layoutValue(
            key: OrbitAskTurnLayout.TurnKey.self, value: (id: id, isReal: slot.isReal, fallbackHeight: slot.height))
    }
}

private struct OrbitAskTurnLayout: Layout {
    // MARK: - Types

    struct TurnKey: LayoutValueKey {
        static let defaultValue: (id: UUID, isReal: Bool, fallbackHeight: CGFloat)? = nil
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
        return CGSize(width: width, height: heights.reduce(0, +) + spacing * CGFloat(max(0, heights.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let heights =
            cache.width == bounds.width && cache.heights.count == subviews.count
            ? cache.heights : arrange(subviews, in: bounds.width)
        var top = bounds.minY
        for (subview, height) in zip(subviews, heights) {
            // Offered what it was measured with. Offered its height, a turn with a table takes more than it said, and
            // the next one lies over its end.
            let isReal = subview[TurnKey.self]?.isReal == true
            subview.place(
                at: CGPoint(x: bounds.minX, y: top), anchor: .topLeading,
                proposal: ProposedViewSize(width: bounds.width, height: isReal ? nil : height))
            top += height + spacing
        }
    }

    private func arrange(_ subviews: Subviews, in width: CGFloat) -> [CGFloat] {
        let measured = subviews.map { subview -> (id: UUID, height: CGFloat?, fallback: CGFloat) in
            guard let turn = subview[TurnKey.self] else { return (UUID(), 0, 0) }
            let size = turn.isReal ? subview.sizeThatFits(ProposedViewSize(width: width, height: nil)) : nil
            return (turn.id, size?.height, turn.fallbackHeight)
        }
        let pairs = measured.map { (id: $0.id, height: $0.height) }
        if Thread.isMainThread {
            return MainActor.assumeIsolated { places.arrange(pairs, width: width, spacing: spacing) }
        }
        Task { @MainActor [places, spacing] in _ = places.arrange(pairs, width: width, spacing: spacing) }
        return measured.map { $0.height ?? $0.fallback }
    }
}
