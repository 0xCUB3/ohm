import SwiftUI

/// The page under a finger on the address, or between two that pinch it, until it comes to rest: sideways through the
/// Space's web tabs and past the last one to a new tab, and up into the tabs. The core says which tab is shown.
@Observable
@MainActor
final class VersoPillDrag {
    // MARK: - Types

    enum Phase {
        case resting, sliding, lifted, settling
    }

    /// A tab on screen, and which side of the shown one it is on. A new one keeps the name it had before it was made.
    struct Slot: Identifiable {
        private static let (noTab, newTab) = (UUID(), UUID())
        let tab: TabStateModel?
        let side: CGFloat
        var isNew = false
        var id: UUID { isNew ? Self.newTab : tab?.id ?? Self.noTab }
    }

    /// Where the last frame drew the page. Only SwiftUI knows it while it animates, and a new drag picks up from there.
    final class Drawn { var (travel, lift) = (CGFloat(0), CGFloat(0)) }

    // MARK: - Static Variables

    /// How far ahead of the finger its speed counts, in seconds.
    private static let lookahead: CGFloat = 0.25
    /// The shares of the way to the next tab, and of the window's height, that a drag has to be headed for.
    private static let (commitShare, openShare) = (CGFloat(0.5), CGFloat(1) / 6)
    /// The share of the window's width that takes a page all the way out.
    private static let reach: CGFloat = 0.65

    // MARK: - Variables

    private(set) var phase = Phase.resting
    /// A share of the way to the tab beside: 1 is the tab before, -1 the tab after.
    private(set) var travel: CGFloat = 0
    /// How far up the finger has the page.
    private(set) var lift: CGFloat = 0
    /// The tabs beside the shown one while it moves, or the one it just left.
    private(set) var beside: [Slot] = []
    private(set) var leftID: UUID?
    private var showsNewTab = false
    @ObservationIgnored var window = CGSize.zero
    @ObservationIgnored let drawn = Drawn()
    @ObservationIgnored private var start: (travel: CGFloat, lift: CGFloat, finger: CGSize)?
    /// Counts the drags, so only the last one's end clears the pages.
    @ObservationIgnored private var count = 0

    // MARK: - Actions - Pages

    func slots(in model: MobileBrowserRootModel) -> [Slot] {
        let shown = Slot(tab: model.shownWebTabID == nil ? nil : model.browser.shownTab, side: 0, isNew: showsNewTab)
        return [shown] + beside.filter { $0.id != shown.id }
    }

    private func begin(at finger: CGSize, in model: MobileBrowserRootModel) {
        let tabs = model.webTabs
        (beside, leftID, showsNewTab) = ([], nil, false)
        for side in [-1, 1] {
            let isNew = side > 0 && model.canAddTab(after: tabs)
            let slot = Slot(tab: model.neighbor(side, in: tabs), side: CGFloat(side), isNew: isNew)
            if slot.tab != nil || isNew, !beside.contains(where: { $0.id == slot.id }) { beside.append(slot) }
        }
        start = (drawn.travel, drawn.lift, finger)
        count += 1
    }

    // MARK: - Actions - Finger

    /// Follows the finger, which has gone `finger` since it came down. The page gives way less where there is no tab.
    func move(by finger: CGSize, canLift: Bool, in model: MobileBrowserRootModel) {
        if start == nil { begin(at: finger, in: model) }
        guard let start, window.width > 0 else { return }
        let travel = start.travel + (finger.width - start.finger.width) / (window.width * Self.reach)
        let hasTab = beside.contains { $0.side == (travel < 0 ? 1 : -1) }
        follow(
            hasTab ? min(1, max(-1, travel)) : Self.band(travel, limit: 2),
            canLift ? max(0, start.lift - finger.height + start.finger.height) : 0)
    }

    /// Follows two fingers that have the page at `scale` of its size.
    func pinch(to scale: CGFloat, in model: MobileBrowserRootModel) {
        if start == nil { begin(at: .zero, in: model) }
        follow(0, max(0, 1 - scale) * window.height * VersoPagePlacement.shrinkHeights)
    }

    private func follow(_ travel: CGFloat, _ lift: CGFloat) {
        let next: Phase = lift > 10 ? .lifted : .sliding
        if phase != next { phase = next }
        if self.travel != travel { self.travel = travel }
        if self.lift != lift { self.lift = lift }
    }

    /// Lets go at `velocity`: to the tab beside, or back. Headed for the tabs, it answers where it left the page.
    func end(velocity: CGSize, in model: MobileBrowserRootModel) -> CGRect? {
        guard start != nil else { return nil }
        let isHeadedUp = abs(velocity.height) >= abs(velocity.width) || lift > window.height * Self.openShare
        if phase == .lifted, isHeadedUp, lift - velocity.height * Self.lookahead > window.height * Self.openShare {
            defer { rest() }
            return VersoPagePlacement(position: travel, lift: lift).frame(in: window)
        }
        let headed = travel + velocity.width * Self.lookahead / (window.width * Self.reach)
        let side: CGFloat = headed < 0 ? 1 : -1
        let (page, before) = (model.selectedPage, beside)
        cancel {
            guard abs(headed) >= Self.commitShare, let next = before.first(where: { $0.side == side }) else { return }
            let left = Slot(tab: model.browser.shownTab, side: -side)
            (self.beside, self.leftID, self.showsNewTab) = ([left], left.id, next.isNew)
            if model.showNeighbor(Int(side), in: model.webTabs) { return }
            (self.beside, self.leftID, self.showsNewTab) = (before, nil, false)
        } rested: {
            if let page, page !== model.selectedPage, !model.selectedSpaceIsLocked { model.tabPictures.capture(page) }
        }
        return nil
    }

    /// Puts the page back, as when the system takes the finger or the app leaves the front, or on with `changes`.
    func cancel(changes: () -> Void = {}, rested: @escaping () -> Void = {}) {
        guard start != nil else { return }
        start = nil
        let ending = count
        withAnimation(UIAccessibility.isReduceMotionEnabled ? .easeOut(duration: 0.14) : OrbitMobileTokens.pageMotion) {
            (phase, travel, lift) = (.settling, 0, 0)
            changes()
        } completion: { [weak self] in
            guard let self, self.count == ending, start == nil else { return }
            rested()
            rest()
        }
    }

    private func rest() {
        (start, phase, travel, lift, beside, leftID, showsNewTab) = (nil, .resting, 0, 0, [], nil, false)
    }

    /// UIKit's rubber band: what is left of `distance` past an end.
    static func band(_ distance: CGFloat, limit: CGFloat) -> CGFloat {
        distance * 0.55 * limit / (abs(distance) * 0.55 + limit)
    }
}

/// Draws a page where the drag has it, without laying anything out again.
struct VersoPagePlacement: GeometryEffect {
    /// A page would be gone after this many heights of the window, but it stops well before.
    static let shrinkHeights: CGFloat = 0.845
    var position: CGFloat
    var lift: CGFloat
    /// Set for the shown page, whose place the next drag picks up from.
    var drawn: VersoPillDrag.Drawn?
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(position, lift) }
        set { (position, lift) = (newValue.first, newValue.second) }
    }

    func frame(in size: CGSize) -> CGRect {
        let scale = max(0.58, 1 - lift / max(1, size.height * Self.shrinkHeights))
        return CGRect(
            x: size.width * (1 - scale) / 2 + position * (size.width + OrbitMobileTokens.pageGap) * scale,
            y: size.height * (1 - scale) * 0.7 - lift * 0.1, width: size.width * scale, height: size.height * scale)
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        if let drawn { (drawn.travel, drawn.lift) = (position, lift) }
        let (frame, scale) = (frame(in: size), frame(in: size).width / max(1, size.width))
        return ProjectionTransform(CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: frame.minX, ty: frame.minY))
    }
}
