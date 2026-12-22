import SwiftUI

/// A swipe along the address bar from one tab to the next, while the finger is
/// down and until the pages come to rest. Which tab is shown stays the core's.
@Observable
@MainActor
final class OrbitMobileTabSwipe {
    // MARK: - Types

    /// Where the last frame drew the shown page. Only SwiftUI knows it while
    /// it animates, and it tells `OrbitMobileSlotPlacement`.
    final class Drawn {
        var travel: CGFloat = 0
    }

    /// A tab on screen during the swipe, and which side of the shown one it is on.
    struct Slot: Identifiable {
        let tab: TabStateModel?
        let side: CGFloat

        /// A window with no tab shows the Start Page, which needs a name too.
        var id: UUID { tab?.id ?? Self.noTab }

        private static let noTab = UUID()
    }

    // MARK: - Static Variables

    /// How far the pages follow a swipe past the last tab.
    private static let resistance: CGFloat = 0.18
    /// The share of the way to the next tab a swipe has to be headed for.
    private static let commitShare: CGFloat = 0.5

    // MARK: - Variables

    /// Where the pages are, as a share of the way to the tab beside: 1 is the
    /// tab before, -1 the tab after.
    private(set) var travel: CGFloat = 0
    private(set) var isMoving = false
    /// The tab just left, until it is off screen.
    private var outgoing: Slot?
    var outgoingID: UUID? { outgoing?.id }
    /// Where the pages were drawn last, which a new swipe picks up from.
    @ObservationIgnored let drawn = Drawn()
    @ObservationIgnored private var start: CGFloat?
    /// Counts the swipes, so only the last one's end clears the pages.
    @ObservationIgnored private var generation = 0

    // MARK: - Actions - Pages

    /// The pages on screen: the shown tab's, and its neighbors during a swipe.
    func slots(shown: TabStateModel?, neighbor: (Int) -> TabStateModel?) -> [Slot] {
        var slots = [Slot(tab: shown, side: 0)]
        guard isMoving else { return slots }
        let others = [outgoing, Slot(tab: neighbor(-1), side: -1), Slot(tab: neighbor(1), side: 1)]
        for case let slot? in others where slot.tab != nil {
            guard !slots.contains(where: { $0.id == slot.id || $0.side == slot.side }) else { continue }
            slots.append(slot)
        }
        return slots
    }

    /// The tab before (-1) or after (1) the shown one.
    static func neighbor(_ direction: Int, of shown: TabStateModel?, in tabs: [TabStateModel]) -> TabStateModel? {
        guard let shown, let index = tabs.firstIndex(where: { $0.id == shown.id }) else {
            return direction > 0 ? tabs.first : tabs.last
        }
        return tabs.indices.contains(index + direction) ? tabs[index + direction] : nil
    }

    // MARK: - Actions - Finger

    /// Follows the finger `distance` along a bar `length` long. The pages stop
    /// short where there is no tab to go to.
    func move(by distance: CGFloat, along length: CGFloat, hasNeighbor: (Int) -> Bool) {
        guard length > 0 else { return }
        if start == nil {
            start = drawn.travel
            generation += 1
            isMoving = true
        }
        let next = (start ?? 0) + distance / length
        var transaction = Transaction()
        transaction.tracksVelocity = true
        withTransaction(transaction) {
            travel = hasNeighbor(next < 0 ? 1 : -1) ? min(1, max(-1, next)) : next * Self.resistance
        }
    }

    /// Lets go with the finger headed `predicted` along the bar. `show` goes to
    /// the tab in that direction, and answers whether the window shows it.
    /// `rested` runs once the pages stand still, with the one just left still
    /// on screen.
    func end(
        predicted: CGFloat, along length: CGFloat, shown: TabStateModel?, animation: Animation?,
        show: (Int) -> Bool, rested: @escaping () -> Void
    ) {
        guard let start, length > 0 else { return }
        self.start = nil
        let headed = start + predicted / length
        let direction = headed < 0 ? 1 : -1
        let ending = generation
        withAnimation(animation) {
            if abs(headed) >= Self.commitShare, show(direction) {
                // Each page animates its own place, so the tab beside goes on
                // from where the finger left it as it becomes the shown one.
                outgoing = Slot(tab: shown, side: CGFloat(-direction))
            }
            travel = 0
        } completion: { [weak self] in
            guard let self, self.generation == ending else { return }
            rested()
            isMoving = false
            outgoing = nil
        }
    }
}

/// Moves a page, or its name in the address bar, to its place in the swipe,
/// without laying anything out again.
struct OrbitMobileSlotPlacement: GeometryEffect {
    var position: CGFloat
    let length: CGFloat
    /// Set for the shown page, whose place the next swipe picks up from.
    var drawn: OrbitMobileTabSwipe.Drawn?

    var animatableData: CGFloat {
        get { position }
        set { position = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        drawn?.travel = position
        return ProjectionTransform(CGAffineTransform(translationX: position * length, y: 0))
    }
}
