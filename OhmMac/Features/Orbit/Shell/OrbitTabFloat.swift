import SwiftUI

/// The lifted tab over its strip. It keeps to the pointer exactly, and only its length and its way to its place move on
/// their own, so it grows into a tab or shrinks into a pin in the person's hand.
struct OrbitTabFloat<Content: View>: View {
    // MARK: - Variables

    let drag: OrbitTabStripDrag
    let geometry: OrbitTabStripGeometry
    @ViewBuilder let content: (OrbitTabStripModel.Entry, CGFloat) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // MARK: - Body

    var body: some View {
        if drag.isFloating, let lift = drag.lift, let place = lift.place {
            let length = geometry.length(isPinned: place.isPinned)
            OrbitTabFloatFrame(
                length: length, settled: drag.isSettling ? 1 : 0, geometry: geometry, pointer: drag.pointer,
                fraction: drag.fraction, restingStart: geometry.restingStart(scroll: drag.scrollOffset) ?? 0
            ) {
                content(lift.entry, $0)
            }
            .animation(OhmMotion.resolved(OhmMotion.tabs, reduceMotion: reduceMotion), value: length)
            .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

/// Draws the tab anew at each length on its way, so its icon and title go along with its edges.
private struct OrbitTabFloatFrame<Content: View>: View, Animatable {
    // MARK: - Variables

    var length: CGFloat
    /// How far along the tab is from the pointer to its place.
    var settled: CGFloat
    let geometry: OrbitTabStripGeometry
    let pointer: CGFloat
    let fraction: CGFloat
    let restingStart: CGFloat
    let content: (CGFloat) -> Content

    nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(length, settled) }
        set { (length, settled) = (newValue.first, newValue.second) }
    }

    // MARK: - Initializers

    init(
        length: CGFloat, settled: CGFloat, geometry: OrbitTabStripGeometry, pointer: CGFloat, fraction: CGFloat,
        restingStart: CGFloat, @ViewBuilder content: @escaping (CGFloat) -> Content
    ) {
        self.length = length
        self.settled = settled
        self.geometry = geometry
        self.pointer = pointer
        self.fraction = fraction
        self.restingStart = restingStart
        self.content = content
    }

    // MARK: - Body

    var body: some View {
        let held = geometry.start(at: pointer, holding: fraction, length: length)
        content(length).frame(width: max(0, length))
            .padding(.leading, max(0, held + (restingStart - held) * settled))
    }
}
