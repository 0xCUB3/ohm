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

    private struct LayoutCacheKey: Hashable {
        let threadID: UUID
        let widthBucket: Int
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
        fileprivate func distance(to range: ClosedRange<CGFloat>) -> CGFloat {
            if top + height < range.lowerBound { return range.lowerBound - (top + height) }
            if top > range.upperBound { return top - range.upperBound }
            return 0
        }
    }

    // MARK: - Static Variables

    private static let (reach, ahead, keep): (CGFloat, CGFloat, CGFloat) = (2, 4, 8)
    private static let keepRealized = 24
    static let tailWindowThreshold = 24
    static let initialTailCount = 18
    static let loadMoreChunk = 24
    private static let least: CGFloat = 80
    private static let maxCachedLayouts = 8
    private static let widthBucketSize: CGFloat = 16
    private static let restDelay: Duration = .milliseconds(350)
    private static let restStep: Duration = .milliseconds(120)

    // MARK: - Variables

    private var opened: Set<PartKey> = []
    private var tailLimit: Int?
    @ObservationIgnored private var slots: [UUID: Slot] = [:]
    @ObservationIgnored private var order: [UUID] = []
    @ObservationIgnored private var activeThreadID: UUID?
    @ObservationIgnored private var lastLayoutWidth: CGFloat = 0
    @ObservationIgnored private var lastSpacing: CGFloat = 16
    @ObservationIgnored private var appliedLayoutCacheKey: LayoutCacheKey?
    @ObservationIgnored private var cachedLayouts: [LayoutCacheKey: [UUID: CGFloat]] = [:]
    @ObservationIgnored private var cachedLayoutOrder: [LayoutCacheKey] = []
    @ObservationIgnored private var pendingPrependIDs: Set<UUID> = []
    @ObservationIgnored private var lastStartIndex = 0
    @ObservationIgnored private(set) var topsRevision = 0
    @ObservationIgnored private var goal: UUID?
    @ObservationIgnored private var offset: CGFloat = 0
    @ObservationIgnored private var width: CGFloat = 0
    @ObservationIgnored private var shift: CGFloat = 0
    @ObservationIgnored private var resting: Task<Void, Never>?
    @ObservationIgnored private var prewarmTask: Task<Void, Never>?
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
        if let slot = slots[id] { return slot }
        let slot = Slot(estimate: 640)
        slots[id] = slot
        return slot
    }

    /// Returns a slot without mutating an existing observed `Slot`.
    func displaySlot(for turn: BrowserAskTurn, initiallyReal: Bool, isNewThread: Bool) -> Slot {
        if let slot = slots[turn.id] { return slot }
        let slot = Slot(estimate: Self.estimate(of: turn))
        slot.isReal = initiallyReal
        slots[turn.id] = slot
        return slot
    }

    func isNewThread(_ turns: [BrowserAskTurn]) -> Bool {
        guard let first = order.first else { return !turns.isEmpty }
        return !turns.contains { $0.id == first }
    }

    private static func startIndex(count: Int, limit: Int?) -> Int {
        guard count > Self.tailWindowThreshold else { return 0 }
        return max(0, count - min(count, limit ?? Self.initialTailCount))
    }

    func visibleStartIndex(for turns: [BrowserAskTurn]) -> Int {
        Self.startIndex(
            count: turns.count, limit: isNewThread(turns) ? Self.initialTailCount : (tailLimit ?? turns.count))
    }

    private var tailStart: Int { Self.startIndex(count: order.count, limit: tailLimit) }

    /// Takes the chat's turns, updating slot bookkeeping outside `body`.
    func sync(_ turns: [BrowserAskTurn], threadID: UUID? = nil) {
        let nextThreadID = threadID ?? turns.first?.id
        guard turns.count != order.count || turns.last?.id != order.last || turns.first?.id != order.first else {
            if activeThreadID == nil { activeThreadID = nextThreadID }
            return
        }
        let opening = isNewThread(turns)
        let nextOrder = turns.map(\.id)
        if opening {
            saveCurrentLayout()
            resting?.cancel()
            prewarmTask?.cancel()
            (resting, prewarmTask, goal, shift, width, offset) = (nil, nil, nil, 0, 0, 0)
            appliedLayoutCacheKey = nil
            activeThreadID = nextThreadID
            pendingPrependIDs.removeAll(keepingCapacity: true)
            let turnIDs = Set(nextOrder)
            slots = slots.filter { turnIDs.contains($0.key) }
            let nextLimit: Int? = turns.count > Self.tailWindowThreshold ? Self.initialTailCount : nil
            if tailLimit != nextLimit { tailLimit = nextLimit }
        } else if turns.count > order.count {
            if let limit = tailLimit {
                tailLimit = min(turns.count, limit + (turns.count - order.count))
            } else if turns.count > Self.tailWindowThreshold {
                tailLimit = turns.count
            }
        }
        order = nextOrder
        for turn in turns where slots[turn.id] == nil { slots[turn.id] = Slot(estimate: Self.estimate(of: turn)) }
        if opening, lastLayoutWidth > 0 {
            restoreCachedLayout(for: activeThreadID, width: lastLayoutWidth, spacing: lastSpacing)
        }
        let start = tailStart
        if !opening, start < lastStartIndex { pendingPrependIDs.formUnion(order[start..<lastStartIndex]) }
        lastStartIndex = start
        realize(order.suffix(opening ? 3 : 1))
        if opening { startPrewarm(turns[start...]) }
        topsRevision &+= 1
    }

    private func startPrewarm(_ turns: ArraySlice<BrowserAskTurn>) {
        let items = turns.reversed().compactMap { turn -> (reply: String, page: BrowserAskReadPage?)? in
            guard !turn.state.isRunning, !turn.reply.isEmpty else { return nil }
            return (turn.reply, turn.citedPage)
        }
        guard !items.isEmpty else { return }
        prewarmTask = Task.detached(priority: .utility) {
            for item in items {
                if Task.isCancelled { break }
                OrbitAskMarkdown.prewarm(item.reply, about: item.page)
            }
        }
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
        pendingPrependIDs.formUnion(order[nextStart..<currentStart])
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
        let viewport = offset...(offset + room)
        var (nearest, bestDistance): (Slot?, CGFloat) = (nil, .infinity)
        for id in order[tailStart...] {
            let slot = slot(of: id)
            guard !slot.isReal else { continue }
            if slot.lies(in: seen) {
                slot.isReal = true
                nearest = nil
                bestDistance = -1
            } else if bestDistance >= 0, slot.lies(in: near) {
                let distance = slot.distance(to: viewport)
                if distance < bestDistance {
                    (nearest, bestDistance) = (slot, distance)
                }
            }
        }
        nearest?.isReal = true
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
                let viewport = self.offset...(self.offset + room)
                var (next, bestDistance): (Slot?, CGFloat) = (nil, .infinity)
                for id in self.order[self.tailStart...] {
                    let slot = self.slot(of: id)
                    let distance = slot.distance(to: viewport)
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
        lastSpacing = spacing
        if width > 0, width.isFinite { lastLayoutWidth = width }
        if self.width == 0 {
            restoreCachedLayout(for: activeThreadID, width: width, spacing: spacing)
        }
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
            for turn in measured where pendingPrependIDs.contains(turn.id) {
                shift += slot(of: turn.id).height + spacing
            }
            pendingPrependIDs.removeAll(keepingCapacity: true)
        }
        top = 0
        var heights: [CGFloat] = []
        heights.reserveCapacity(measured.count)
        for turn in measured {
            let slot = slot(of: turn.id)
            if slot.top != top { (slot.top, changed) = (top, true) }
            heights.append(slot.height)
            top += slot.height + spacing
        }
        if changed { topsRevision &+= 1 }
        return heights
    }

    private static func widthBucket(for width: CGFloat) -> Int {
        guard width > 0, width.isFinite else { return 0 }
        return Int((width / widthBucketSize).rounded())
    }

    private func touchCachedLayout(_ key: LayoutCacheKey) {
        cachedLayoutOrder.removeAll { $0 == key }
        cachedLayoutOrder.append(key)
        while cachedLayoutOrder.count > Self.maxCachedLayouts {
            let oldest = cachedLayoutOrder.removeFirst()
            cachedLayouts.removeValue(forKey: oldest)
        }
    }

    private func saveCurrentLayout() {
        guard let threadID = activeThreadID, width > 0, width.isFinite else { return }
        var heights: [UUID: CGFloat] = [:]
        heights.reserveCapacity(slots.count)
        for (id, slot) in slots where !slot.isGuess {
            heights[id] = slot.height
        }
        guard !heights.isEmpty else { return }
        let key = LayoutCacheKey(threadID: threadID, widthBucket: Self.widthBucket(for: width))
        cachedLayouts[key] = heights
        touchCachedLayout(key)
    }

    private func restoreCachedLayout(for threadID: UUID?, width: CGFloat, spacing: CGFloat) {
        guard let threadID, width > 0, width.isFinite else { return }
        let key = LayoutCacheKey(threadID: threadID, widthBucket: Self.widthBucket(for: width))
        guard appliedLayoutCacheKey != key, let heights = cachedLayouts[key] else { return }
        touchCachedLayout(key)
        var restoredAny = false
        for (id, height) in heights {
            guard let slot = slots[id] else { continue }
            slot.height = height
            slot.isGuess = false
            restoredAny = true
        }
        appliedLayoutCacheKey = key
        guard restoredAny else { return }
        var top: CGFloat = 0
        for id in order[tailStart...] {
            guard let slot = slots[id] else { continue }
            slot.top = top
            top += slot.height + spacing
        }
        topsRevision &+= 1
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
    @Entry var orbitAskWidth: CGFloat?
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
    var threadID: UUID? = nil
    @ViewBuilder let row: (Int, BrowserAskTurn) -> Row
    /// What stands below the last turn.
    @ViewBuilder let footer: Footer

    private var syncKey: SyncKey {
        SyncKey(count: turns.count, firstID: turns.first?.id, lastID: turns.last?.id)
    }

    // MARK: - Body

    var body: some View {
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
                        for: turn, initiallyReal: index >= turns.count - 3, isNewThread: false)
                    OrbitAskTurnSlot(slot: slot, id: turn.id) { row(index, turn) }.id(turn.id)
                }
            }
            footer
        }
        .onChange(of: syncKey, initial: true) { places.sync(turns, threadID: threadID) }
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
        let heights: [CGFloat]
        if cache.width == bounds.width, cache.heights.count == subviews.count {
            heights = cache.heights
        } else {
            heights = arrange(subviews, in: bounds.width)
            cache = Cache(width: bounds.width, heights: heights)
        }
        var top = bounds.minY
        for (subview, height) in zip(subviews, heights) {
            let isReal = subview[TurnKey.self]?.isReal == true
            subview.place(
                at: CGPoint(x: bounds.minX, y: top), anchor: .topLeading,
                proposal: Self.proposal(width: bounds.width, isReal: isReal, height: height))
            top += height + spacing
        }
    }

    /// Real turns are measured and placed with the exact same unconstrained-height proposal; placeholders take their slot height.
    private static func proposal(width: CGFloat, isReal: Bool, height: CGFloat? = nil) -> ProposedViewSize {
        ProposedViewSize(width: width, height: isReal ? nil : height)
    }

    private func arrange(_ subviews: Subviews, in width: CGFloat) -> [CGFloat] {
        let measured = subviews.map { subview -> (id: UUID, height: CGFloat?, fallback: CGFloat) in
            guard let turn = subview[TurnKey.self] else { return (UUID(), 0, 0) }
            let size = turn.isReal ? subview.sizeThatFits(Self.proposal(width: width, isReal: true)) : nil
            return (turn.id, size?.height, turn.fallbackHeight)
        }
        guard Thread.isMainThread else { return measured.map { $0.height ?? $0.fallback } }
        let pairs = measured.map { (id: $0.id, height: $0.height) }
        return MainActor.assumeIsolated { places.arrange(pairs, width: width, spacing: spacing) }
    }
}
