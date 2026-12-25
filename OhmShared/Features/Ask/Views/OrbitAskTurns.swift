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
    private static let (reach, ahead): (CGFloat, CGFloat) = (2, 4)
    /// How far they stay realized once rested, and the minimum realized count before evicting anything.
    private static let keep: CGFloat = 8
    private static let keepRealized = 24
    /// Progressive tail-window sizing so long threads mount fast on frame 1.
    static let tailWindowThreshold = 24
    static let initialTailCount = 18
    static let loadMoreChunk = 24
    /// The least a guess gives way to.
    private static let least: CGFloat = 80
    /// How long scrolling must rest before background warm-up/eviction begins, and spacing between steps.
    private static let restDelay: Duration = .milliseconds(350)
    private static let restStep: Duration = .milliseconds(120)

    // MARK: - Variables

    /// What the person opened, by turn and part. It outlives the views, which come and go.
    private var opened: Set<String> = []
    /// How many trailing turns are mounted when a thread exceeds `tailWindowThreshold`; `nil` uses the default window.
    private var tailLimit: Int?
    @ObservationIgnored private var slots: [UUID: Slot] = [:]
    /// Slots created for a newly opened thread during `body` before `sync(_:)` runs, adopted in place by `sync(_:)`.
    @ObservationIgnored private var pendingSlots: [UUID: Slot] = [:]
    @ObservationIgnored private var order: [UUID] = []
    @ObservationIgnored private var knownIDs: Set<UUID> = []
    @ObservationIgnored private var pendingPrependIDs: [UUID] = []
    @ObservationIgnored private var lastStartIndex = 0
    @ObservationIgnored private(set) var topsRevision = 0
    /// The turn the chat is on its way to, which is laid out wherever it is.
    @ObservationIgnored private var goal: UUID?
    /// Where the window starts.
    @ObservationIgnored private var offset: CGFloat = 0
    @ObservationIgnored private var width: CGFloat = 0
    /// How far everything on show had to move, once no guess above was left to take it.
    @ObservationIgnored private var shift: CGFloat = 0
    @ObservationIgnored private var resting: Task<Void, Never>?
    @ObservationIgnored private var lastLookTime: ContinuousClock.Instant = .now
    @ObservationIgnored private var lastRoom: CGFloat = 0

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
        if let slot = pendingSlots[id] { return slot }
        let slot = Slot(estimate: 640)
        slots[id] = slot
        return slot
    }

    /// Returns a slot for rendering without mutating an already-observed `Slot`.
    /// When opening a brand-new thread before `sync(_:)` runs, slots are held in `pendingSlots` and adopted by `sync`.
    func displaySlot(for turn: BrowserAskTurn, initiallyReal: Bool, isNewThread: Bool) -> Slot {
        if isNewThread {
            if let slot = pendingSlots[turn.id] { return slot }
            let slot = Slot(estimate: Self.estimate(of: turn))
            slot.isReal = initiallyReal
            pendingSlots[turn.id] = slot
            return slot
        }
        if let slot = slots[turn.id] { return slot }
        let slot = Slot(estimate: Self.estimate(of: turn))
        slot.isReal = initiallyReal
        slots[turn.id] = slot
        return slot
    }

    /// Pure read-only check for whether `turns` belongs to a different thread than the one currently held.
    func isNewThread(_ turns: [BrowserAskTurn]) -> Bool {
        guard let first = order.first else { return !turns.isEmpty }
        return !turns.contains { $0.id == first }
    }

    /// Pure read-only start index for the active tail window so `body` never mutates `@Observable` state.
    func visibleStartIndex(for turns: [BrowserAskTurn]) -> Int {
        guard turns.count > Self.tailWindowThreshold else { return 0 }
        let limit = isNewThread(turns) ? Self.initialTailCount : (tailLimit ?? turns.count)
        return max(0, turns.count - limit)
    }

    private func effectiveTailCount(total: Int) -> Int {
        guard total > Self.tailWindowThreshold else { return total }
        return min(total, tailLimit ?? Self.initialTailCount)
    }

    /// Takes the chat's turns, updating slot bookkeeping outside `body`.
    func sync(_ turns: [BrowserAskTurn]) {
        guard turns.count != order.count || turns.last?.id != order.last || turns.first?.id != order.first else {
            return
        }
        let opening = isNewThread(turns)
        if opening {
            resting?.cancel()
            resting = nil
            let turnIDs = Set(turns.map(\.id))
            slots = pendingSlots.filter { turnIDs.contains($0.key) }
            pendingSlots.removeAll()
            knownIDs = []
            pendingPrependIDs = []
            goal = nil
            shift = 0
            width = 0
            offset = 0
            let nextLimit: Int? = turns.count > Self.tailWindowThreshold ? Self.initialTailCount : nil
            if tailLimit != nextLimit { tailLimit = nextLimit }
            lastStartIndex = max(0, turns.count - effectiveTailCount(total: turns.count))
        } else {
            pendingSlots.removeAll()
            if turns.count > order.count {
                let delta = turns.count - order.count
                if let limit = tailLimit {
                    tailLimit = min(turns.count, limit + delta)
                } else if turns.count > Self.tailWindowThreshold {
                    tailLimit = min(turns.count, order.count + delta)
                }
            }
        }
        order = turns.map(\.id)
        for turn in turns where slots[turn.id] == nil {
            slots[turn.id] = Slot(estimate: Self.estimate(of: turn))
        }
        let start = max(0, order.count - effectiveTailCount(total: order.count))
        let newlyVisible = order[start...].filter { !knownIDs.contains($0) }
        if !opening, start < lastStartIndex {
            let prependedSet = Set(order[start..<lastStartIndex])
            pendingPrependIDs.append(contentsOf: newlyVisible.filter { prependedSet.contains($0) })
        }
        lastStartIndex = start
        for id in order.suffix(opening ? 3 : 1) {
            let s = slot(of: id)
            if !s.isReal { s.isReal = true }
        }
        topsRevision &+= 1
    }

    /// Expands the mounted tail window upward by one chunk, preserving the current reading offset.
    func loadEarlierTurns() {
        let currentTail = effectiveTailCount(total: order.count)
        let currentStart = max(0, order.count - currentTail)
        guard currentStart > 0 else { return }
        let nextTail = min(order.count, currentTail + Self.loadMoreChunk)
        let nextStart = max(0, order.count - nextTail)
        guard nextStart < currentStart else { return }
        pendingPrependIDs.append(contentsOf: order[nextStart..<currentStart])
        lastStartIndex = nextStart
        tailLimit = nextTail >= order.count ? order.count : nextTail
        topsRevision &+= 1
    }

    /// Automatically prepends earlier turns when the user scrolls near the top edge.
    func loadEarlierIfNeeded(nearTopOffset: CGFloat, isUserScrolling: Bool) {
        let currentTail = effectiveTailCount(total: order.count)
        guard isUserScrolling, nearTopOffset < 120, order.count > currentTail, pendingPrependIDs.isEmpty else {
            return
        }
        loadEarlierTurns()
    }

    /// About how tall `turn` is: its lines as they wrap, and what stands around them.
    private static func estimate(of turn: BrowserAskTurn) -> CGFloat {
        var (lines, length) = (0, 0)
        for byte in turn.reply.utf8 {
            if byte == 0x0A { (lines, length) = (lines + 1 + length / 100, 0) } else { length += 1 }
        }
        return 190 + CGFloat(lines + 1 + length / 100) * 21
    }

    /// Returns visible turn top offsets alongside the index of the first visible turn in the full chat.
    func visibleTops() -> (startIndex: Int, tops: [CGFloat]) {
        guard !order.isEmpty else { return (0, []) }
        let start = max(0, order.count - effectiveTailCount(total: order.count))
        return (start, order[start...].map { slot(of: $0).top })
    }

    /// Lays out turn `id` and those around it, expanding the tail window if needed.
    func reach(_ id: UUID) {
        goal = id
        guard let index = order.firstIndex(of: id) else { return }
        let currentTail = effectiveTailCount(total: order.count)
        let neededTail = min(order.count, order.count - max(0, index - 2))
        if neededTail > currentTail {
            let currentStart = max(0, order.count - currentTail)
            let nextStart = max(0, order.count - neededTail)
            if nextStart < currentStart {
                pendingPrependIDs.append(contentsOf: order[nextStart..<currentStart])
                lastStartIndex = nextStart
            }
            tailLimit = neededTail
            topsRevision &+= 1
        }
        for near in max(0, index - 1)...min(order.count - 1, index + 1) {
            let s = slot(of: order[near])
            if !s.isReal { s.isReal = true }
        }
    }

    var isLeaving: Bool { goal != nil }

    /// The person moved the chat themselves, or it got there.
    func arrive() { goal = nil }

    /// Takes in where the chat is, and lays out what comes near. Never evicts turns mid-flick so active scrolling
    /// stays free of `NSTextView` teardown stalls.
    func look(offset: CGFloat, room: CGFloat) {
        self.offset = offset
        lastRoom = room
        lastLookTime = .now
        guard room > 0 else { return }
        let start = max(0, order.count - effectiveTailCount(total: order.count))
        let (near, seen) = (range(Self.reach, room), range(0.25, room))
        var isBusy = false
        for id in order[start...] {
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

    /// A turn that is there and farther off than `reach`. The last stays, since it may be growing, and is where the
    /// person comes back to. Never drops below `keepRealized` mounted turns.
    private func letGo(past reach: CGFloat, _ room: CGFloat) -> Slot? {
        guard goal == nil else { return nil }
        let start = max(0, order.count - effectiveTailCount(total: order.count))
        let visible = order[start...]
        guard visible.count > Self.keepRealized else { return nil }
        let realCount = visible.reduce(0) { $0 + (slot(of: $1).isReal ? 1 : 0) }
        guard realCount > Self.keepRealized else { return nil }
        let kept = range(reach, room)
        return visible.dropLast().lazy.map(slot).first { $0.isReal && !$0.lies(in: kept) }
    }

    /// Reuses one debounced background task to warm nearby turns and evict only far-off turns once scrolling rests.
    private func scheduleRest() {
        guard resting == nil else { return }
        resting = Task { [weak self] in
            while let self, !Task.isCancelled {
                let elapsed = self.lastLookTime.duration(to: .now)
                if elapsed < Self.restDelay {
                    let remaining = Self.restDelay - elapsed
                    guard (try? await Task.sleep(for: remaining)) != nil else { break }
                    continue
                }
                let room = self.lastRoom
                guard room > 0 else { break }
                let start = max(0, self.order.count - self.effectiveTailCount(total: self.order.count))
                let ahead = self.range(Self.ahead, room)
                let next = self.order[start...].map(self.slot).filter { !$0.isReal && $0.lies(in: ahead) }
                    .min { abs($0.top - self.offset) < abs($1.top - self.offset) }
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

    /// Something in turn `id` that starts above the window is about to get another height by itself.
    func growsAbove(_ id: UUID?) { if let id { slots[id]?.growsAbove = true } }

    /// Where each of the turns goes, `width` wide, given how tall each that is there is by now. What is on show stays
    /// where it is: a turn above it that turns out taller takes the room from those above it nobody has seen.
    func arrange(_ measured: [(id: UUID, height: CGFloat?)], width: CGFloat, spacing: CGFloat) -> [CGFloat] {
        var (top, owed, highest, changed): (CGFloat, CGFloat, Int?, Bool) = (0, 0, nil, false)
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
            if slot.height != height { changed = true }
            (slot.height, slot.isGuess) = (height, false)
        }
        if self.width == 0, improveGuesses() { changed = true }
        self.width = width
        if let highest, owed != 0 {
            let guesses = measured[..<highest].map { slot(of: $0.id) }.filter(\.isGuess)
            for (index, slot) in guesses.enumerated() {
                let height = max(Self.least, slot.height - owed / CGFloat(guesses.count - index))
                owed -= slot.height - height
                if slot.height != height {
                    slot.height = height
                    changed = true
                }
            }
            shift += owed
        }
        if !pendingPrependIDs.isEmpty {
            let prepended = Set(pendingPrependIDs)
            pendingPrependIDs.removeAll()
            var added: CGFloat = 0
            for turn in measured where prepended.contains(turn.id) {
                added += slot(of: turn.id).height + spacing
            }
            shift += added
        }
        top = 0
        var heights: [CGFloat] = []
        heights.reserveCapacity(measured.count)
        for turn in measured {
            let slot = slot(of: turn.id)
            knownIDs.insert(turn.id)
            if slot.top != top {
                slot.top = top
                changed = true
            }
            heights.append(slot.height)
            top += slot.height + spacing
        }
        if changed { topsRevision &+= 1 }
        return heights
    }

    /// Sets the guesses by how tall the turns seen so far are for their text. It is done as the chat opens, at its end.
    private func improveGuesses() -> Bool {
        let known = slots.values.filter { !$0.isGuess }
        let estimates = known.reduce(0) { $0 + $1.estimate }
        guard estimates > 0 else { return false }
        let ratio = known.reduce(0) { $0 + $1.height } / estimates
        var changed = false
        for slot in slots.values where slot.isGuess {
            let height = max(Self.least, slot.estimate * ratio)
            if slot.height != height {
                slot.height = height
                changed = true
            }
        }
        return changed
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
        let hiddenCount = start
        VStack(alignment: .leading, spacing: spacing) {
            if hiddenCount > 0 {
                Button {
                    places.loadEarlierTurns()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 11, weight: .medium))
                        Text("Load earlier messages")
                        Text(hiddenCount, format: .number)
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("orbit-ask-load-earlier")
            }
            OrbitAskTurnLayout(places: places, spacing: spacing) {
                ForEach(IndexedTurns(base: turns[start...]), id: \.turn.id) { index, turn in
                    let slot = places.displaySlot(
                        for: turn, initiallyReal: index >= turns.count - 3, isNewThread: isNew)
                    OrbitAskTurnSlot(slot: slot, id: turn.id) { row(index, turn) }
                        .id(turn.id)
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
