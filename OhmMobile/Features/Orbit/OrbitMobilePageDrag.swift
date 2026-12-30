import SwiftUI
import UIKit

/// The shown page under a finger on the address bar, or between two that pinch
/// it, and until it comes to rest: sideways to the tab beside, and up into the
/// tab overview. Which tab is shown stays the core's, and what covers the page the presentation's.
///
/// Every number here is Safari's, measured from its own drags.
@Observable
@MainActor
final class OrbitMobilePageDrag {
    // MARK: - Types

    enum Phase {
        case resting
        case sliding
        case lifted
        /// Far enough up for the tabs to show behind the page.
        case overTabs
        case pinched
        case settling
    }

    struct Place: Equatable {
        /// A share of the way to the tab beside: 1 is the tab before, -1 the
        /// tab after.
        var travel: CGFloat = 0
        /// How far up the finger has the page.
        var lift: CGFloat = 0
    }

    /// Where the last frame drew the shown page. Only SwiftUI knows it while
    /// it animates, and it tells `OrbitMobilePagePlacement`.
    final class Drawn {
        var place = Place()
    }

    /// A tab on screen during the drag, and which side of the shown one it is on.
    struct Slot: Identifiable {
        let tab: TabStateModel?
        let side: CGFloat
        /// A tab the drag makes, which comes up from behind the page.
        var isNew = false

        /// A window with no tab shows the Start Page, which needs a name too,
        /// and a new tab keeps the one it had before it was made.
        var id: UUID { isNew ? Self.newTab : tab?.id ?? Self.noTab }

        private static let noTab = UUID()
        private static let newTab = UUID()
    }

    // MARK: - Static Variables

    /// How far ahead of the finger its speed counts, in seconds.
    private static let lookahead: CGFloat = 0.25
    /// The share of the way to the next tab a drag has to be headed for.
    private static let commitShare: CGFloat = 0.5
    /// The shares of the window's height that a drag has to be headed for to
    /// open the tabs, and that bring them up behind the page.
    private static let openShare: CGFloat = 1 / 6
    private static let revealShare: CGFloat = 1 / 3
    /// The share of the window's width that takes a page all the way out.
    private static let reach: CGFloat = 0.65
    /// Where the bar starts to make way for the page.
    private static let liftedDistance: CGFloat = 10

    // MARK: - Variables

    /// The tabs that come up behind the page, which it goes to when let go of on its way there.
    @ObservationIgnored weak var overview: OrbitMobileOverviewTransition?
    private(set) var place = Place() { didSet { moveBar() } }
    private(set) var phase = Phase.resting { didSet { moveBar() } }
    /// The bar makes way for a page on its way up, unless letting go would
    /// show the tab beside.
    private(set) var hidesBar = false
    /// Where the bar has the page: as the finger does, until it makes way. It
    /// would be drawn again for every point of a finger that has gone up.
    private(set) var barTravel: CGFloat = 0
    /// How the page comes to rest, or nil while the finger has it.
    private(set) var settling: Animation?
    /// The tab just left, until it is off screen.
    private var outgoing: Slot?
    private var showsNewTab = false
    @ObservationIgnored var window = CGSize.zero
    /// Where the pages were drawn last, which a new drag picks up from.
    @ObservationIgnored let drawn = Drawn()
    /// Where the pages and the finger were as the drag began.
    @ObservationIgnored private var start: (place: Place, finger: CGSize)?
    /// Cached neighbors for the active drag so every tick avoids linear scanning.
    @ObservationIgnored private var cachedNeighbors: CachedNeighbors?
    /// Counts the drags, so only the last one's end clears the pages.
    @ObservationIgnored private var generation = 0

    private struct CachedNeighbors {
        let shownID: UUID?
        let previous: TabStateModel?
        let next: TabStateModel?
    }

    var isMoving: Bool { phase != .resting }
    var outgoingID: UUID? { outgoing?.id }

    /// Whether the tabs are up behind the page the fingers have.
    var showsTabs: Bool { phase == .overTabs || phase == .pinched }

    // MARK: - Actions - Pages

    /// The pages on screen: the shown tab's, and its neighbors during a drag.
    func slots(shown: TabStateModel?, neighbor: (Int) -> TabStateModel?, canAdd: Bool) -> [Slot] {
        var slots = [Slot(tab: shown, side: 0, isNew: showsNewTab)]
        guard isMoving else { return slots }
        let next = Slot(tab: neighbor(1), side: 1, isNew: canAdd)
        for case let slot? in [outgoing, Slot(tab: neighbor(-1), side: -1), next] where slot.tab != nil || slot.isNew {
            guard !slots.contains(where: { $0.id == slot.id || $0.side == slot.side }) else { continue }
            slots.append(slot)
        }
        return slots
    }

    /// The tab before (-1) or after (1) the shown one, cached during an active drag gesture.
    func neighbor(_ direction: Int, of shown: TabStateModel?, in tabs: [TabStateModel]) -> TabStateModel? {
        if let cached = cachedNeighbors, isMoving, cached.shownID == shown?.id {
            return direction < 0 ? cached.previous : cached.next
        }
        let previous = Self.neighbor(-1, of: shown, in: tabs)
        let next = Self.neighbor(1, of: shown, in: tabs)
        if isMoving {
            cachedNeighbors = CachedNeighbors(shownID: shown?.id, previous: previous, next: next)
        }
        return direction < 0 ? previous : next
    }

    /// The tab before (-1) or after (1) the shown one.
    static func neighbor(_ direction: Int, of shown: TabStateModel?, in tabs: [TabStateModel]) -> TabStateModel? {
        guard let shown, let index = tabs.firstIndex(where: { $0.id == shown.id }) else {
            return direction > 0 ? tabs.first : tabs.last
        }
        return tabs.indices.contains(index + direction) ? tabs[index + direction] : nil
    }

    // MARK: - Actions - Finger

    /// Follows the finger, which has gone `finger` since it came down. The
    /// pages give way less and less where there is no tab to go to.
    func move(by finger: CGSize, canLift: Bool, canShow: (Int) -> Bool) {
        guard window.width > 0 else { return }
        let start = begin(at: finger)
        let travel = start.place.travel + (finger.width - start.finger.width) / (window.width * Self.reach)
        let lift = canLift ? max(0, start.place.lift - finger.height + start.finger.height) : 0
        let next: Phase =
            lift > window.height * Self.revealShare ? .overTabs : lift > Self.liftedDistance ? .lifted : .sliding
        follow(
            Place(
                travel: canShow(travel < 0 ? 1 : -1) ? min(1, max(-1, travel)) : Self.band(travel, limit: 2),
                lift: lift),
            in: next)
    }

    /// Follows two fingers that have the page at `scale` of its size.
    func pinch(to scale: CGFloat) {
        guard window.height > 0, overview?.canOpen == true else { return }
        _ = begin(at: .zero)
        follow(Place(lift: max(0, pinchLift(of: 1 - scale))), in: .pinched)
    }

    /// Lets go with the page growing at `speed` times its size a second.
    func endPinch(speed: CGFloat) {
        end(velocity: CGSize(width: 0, height: pinchLift(of: speed)), canLift: true)
    }

    /// How far up a finger would have the page smaller by `share`.
    private func pinchLift(of share: CGFloat) -> CGFloat {
        share * window.height * OrbitMobilePagePlacement.shrinkHeights
    }

    private func begin(at finger: CGSize) -> (place: Place, finger: CGSize) {
        if let start { return start }
        let start = (drawn.place, finger)
        self.start = start
        generation += 1
        return start
    }

    private func follow(_ next: Place, in nextPhase: Phase) {
        if nextPhase != phase {
            if nextPhase == .overTabs, phase != .overTabs, phase != .pinched {
                if let view = overview?.hostView {
                    UIImpactFeedbackGenerator(style: .medium, view: view).impactOccurred()
                } else {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                }
            }
            (phase, settling) = (nextPhase, nil)
        }
        var transaction = Transaction()
        transaction.tracksVelocity = true
        withTransaction(transaction) { place = next }
        if nextPhase != .sliding || overview?.phase == .interactive {
            overview?.pull(to: min(1, place.lift / (window.height * Self.revealShare)))
        }
    }

    private func moveBar() {
        let hides = showsTabs || phase == .lifted && abs(place.travel) < Self.commitShare
        if hides != hidesBar { hidesBar = hides }
        if !hides, barTravel != place.travel { barTravel = place.travel }
    }

    /// Cancels an interrupted drag (such as a system home swipe or app switch) without opening Tab Overview.
    func cancel() {
        guard start != nil else { return }
        start = nil
        let ending = generation
        let animation =
            UIAccessibility.isReduceMotionEnabled ? OrbitMobileTokens.contentMotion : OrbitMobileTokens.pageMotion
        withAnimation(animation) {
            phase = .settling
            settling = animation
            place = Place()
        } completion: { [weak self] in
            guard let self, self.generation == ending else { return }
            overview?.letGo()
            rest()
        }
    }

    /// Lets go with the finger moving at `velocity`: into the tabs when the
    /// page is headed there, and otherwise aside or back. `show` goes to the
    /// tab in a direction and answers whether the window shows it. `rested`
    /// runs once the pages stand still, with the one just left still on screen.
    func end(
        velocity: CGSize, shown: TabStateModel? = nil, isAdding: Bool = false, canLift: Bool = true,
        show: (Int) -> Bool = { _ in false },
        rested: @escaping () -> Void = {}
    ) {
        guard start != nil else { return }
        start = nil
        let lift = place.lift - velocity.height * Self.lookahead
        if canLift,
            phase == .overTabs
                || lift > window.height * Self.openShare && abs(velocity.height) >= abs(velocity.width)
        {
            return open(velocity: velocity)
        }
        let ending = generation
        let travel = place.travel + velocity.width * Self.lookahead / (window.width * Self.reach)
        let direction = travel < 0 ? 1 : -1
        let animation =
            UIAccessibility.isReduceMotionEnabled ? OrbitMobileTokens.contentMotion : OrbitMobileTokens.pageMotion
        withAnimation(animation) {
            phase = .settling
            settling = animation
            place = Place()
            if abs(travel) >= Self.commitShare {
                // Each page animates its own place, so the tab beside goes on
                // from where the finger left it as it becomes the shown one.
                // Showing it can draw at once, so its place comes first.
                outgoing = Slot(tab: shown, side: CGFloat(-direction))
                showsNewTab = isAdding && direction > 0
                if !show(direction) { (outgoing, showsNewTab) = (nil, false) }
            }
        } completion: { [weak self] in
            guard let self, self.generation == ending else { return }
            rested()
            overview?.letGo()
            rest()
        }
    }

    /// Hands the page to the tabs from where the finger left it.
    private func open(velocity: CGSize) {
        let (lift, travel) = (max(0, drawn.place.lift), drawn.place.travel)
        let scale = OrbitMobilePagePlacement.scale(lift: lift, height: window.height)
        let frame = CGRect(
            x: window.width * (1 - scale) / 2 + travel * (window.width + OrbitMobileTokens.pageGap) * scale,
            y: window.height * (1 - scale) / 2 - lift * OrbitMobilePagePlacement.rise,
            width: window.width * scale, height: window.height * scale)
        overview?.open(
            from: frame,
            velocity: CGVector(
                dx: min(2, max(-2, velocity.width / window.width)),
                dy: min(2, max(-2, velocity.height / window.height))),
            fromDrag: true)
        generation += 1
        rest()
    }

    private func rest() {
        (phase, settling) = (.resting, nil)
        (outgoing, showsNewTab) = (nil, false)
        cachedNeighbors = nil
        place = Place()
    }

    /// UIKit's rubber band: what is left of `distance` past an end.
    nonisolated static func band(_ distance: CGFloat, limit: CGFloat) -> CGFloat {
        let pull = abs(distance) * 0.55
        return (distance < 0 ? -1 : 1) * pull * limit / (pull + limit)
    }
}

/// Draws a page where the drag has it, without laying anything out again.
struct OrbitMobilePagePlacement: GeometryEffect {
    // MARK: - Static Variables

    /// A page is gone after this many heights of the window, but for the
    /// resistance that starts at `smallest`.
    static let shrinkHeights: CGFloat = 0.63
    private static let smallest: CGFloat = 0.62
    private static let resistance: CGFloat = 0.4
    /// The share of the finger's way up that the page's middle goes.
    static let rise: CGFloat = 0.34
    /// Where the pages beside begin to shrink at half the pace.
    private static let besideScale: CGFloat = 0.75
    private static let newTabScale: CGFloat = 0.8

    // MARK: - Variables

    var position: CGFloat
    var lift: CGFloat
    let isNew: Bool
    /// Set for the shown page, whose place the next drag picks up from.
    let drawn: OrbitMobilePageDrag.Drawn?

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(position, lift) }
        set { (position, lift) = (newValue.first, newValue.second) }
    }

    // MARK: - Actions

    /// How large the finger has the page at `lift` in a window `height` tall.
    static func scale(lift: CGFloat, height: CGFloat) -> CGFloat {
        let scale = 1 - lift / max(1, height * shrinkHeights)
        return scale >= smallest ? scale : smallest - OrbitMobilePageDrag.band(smallest - scale, limit: resistance)
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        drawn?.place = .init(travel: position, lift: lift)
        let shown = Self.scale(lift: lift, height: size.height)
        let beside = max(shown, (shown + Self.besideScale) / 2)
        let share = min(1, abs(position))
        let scale =
            isNew ? shown * (1 - (1 - Self.newTabScale) * share) : shown + (beside - shown) * share
        let offset = isNew ? 0 : position * (size.width + OrbitMobileTokens.pageGap) * beside
        return ProjectionTransform(
            CGAffineTransform(
                translationX: size.width * (1 - scale) / 2 + offset,
                y: size.height * (1 - scale) / 2 - lift * Self.rise
            )
            .scaledBy(x: scale, y: scale))
    }
}
