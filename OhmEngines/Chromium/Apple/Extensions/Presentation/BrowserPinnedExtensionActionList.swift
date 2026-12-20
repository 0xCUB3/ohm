import SwiftUI

/// A Space's pinned extension tiles in the sidebar, in the order the person
/// left them. Where the strip can be reordered, a tile dragged horizontally
/// slides with the pointer while the others close up around the gap where it
/// would land, and letting go settles it there.
struct BrowserPinnedExtensionActionList: View {
    // MARK: - Types

    /// The Space whose strip this is, and how its tiles move.
    struct Reordering {
        let space: BrowserSpaceIdentity
        /// Moves a tile to just before another, or to the end before none.
        let move: (_ extensionID: String, _ beforeID: String?) -> Void
    }

    private struct ActiveDrag: Equatable {
        let extensionID: String
        let gapIndex: Int
        let translationX: CGFloat
    }

    // MARK: - Static Variables

    private static let stripCoordinateSpace = "browser-pinned-extension-strip"

    // MARK: - Variables

    let actions: [BrowserExtensionActionPresentation]
    let perform: (BrowserExtensionActionPresentation, BrowserExtensionPopupAnchor?) -> Void
    var prepare: (BrowserExtensionActionPresentation) -> Void = { _ in }
    var presentMenu:
        (BrowserExtensionActionPresentation, BrowserExtensionPopupAnchor?) ->
            Void = { _, _ in }
    /// How the tiles move, or nil for a strip that keeps its order.
    var reordering: Reordering?
    /// The Space whose strip this is, whether or not it can be reordered.
    var spaceID: UUID?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var activeDrag: ActiveDrag?

    var body: some View {
        let order = actions.map(\.id)
        let currentDrag = resolvedDrag(for: order)
        let layout = slotLayout(for: order, drag: currentDrag)
        let tiles = actions.enumerated().map { index, action in
            let isDragged = currentDrag?.extensionID == action.id
            return (
                id: action.id,
                view: BrowserPinnedExtensionActionButton(
                    action: action,
                    perform: { perform(action, $0) },
                    prepare: { prepare(action) },
                    presentMenu: { presentMenu(action, $0) },
                    isCarrying: currentDrag != nil
                )
                .scaleEffect(isDragged && !reduceMotion ? 1.06 : 1)
                .offset(x: isDragged ? (currentDrag?.translationX ?? 0) : 0)
                .zIndex(isDragged ? 1 : 0)
                .gesture(
                    dragGesture(for: action.id, startIndex: index, order: order),
                    isEnabled: reordering != nil && order.count > 1
                )
            )
        }
        GeometryReader { proxy in
            ScrollView(.horizontal) {
                layout {
                    ForEach(tiles, id: \.id) { @Sendable tile in
                        tile.view
                    }
                }
                .coordinateSpace(name: Self.stripCoordinateSpace)
                .animation(reduceMotion ? nil : OrbitTokens.microSpring, value: layout.slots)
                // The slots run left to right in every language, as the drag
                // reads them from the pointer's place in the strip.
                .environment(\.layoutDirection, .leftToRight)
                // Size the scroll content in both axes so the buttons stay
                // centered when the viewport is laid out again.
                .frame(
                    minWidth: proxy.size.width,
                    minHeight: proxy.size.height
                )
            }
            .scrollIndicators(.hidden)
            .scrollDisabled(currentDrag != nil)
        }
    }

    // MARK: - Actions - Reordering

    private func resolvedDrag(for ids: [String]) -> ActiveDrag? {
        guard reordering != nil, ids.count > 1, let activeDrag, ids.contains(activeDrag.extensionID) else {
            return nil
        }
        return activeDrag
    }

    /// The row's slots for `ids`, with the gap a tile carried from this strip
    /// holds open.
    private func slotLayout(for ids: [String], drag: ActiveDrag?) -> BrowserPinnedExtensionSlotLayout {
        var layout = BrowserPinnedExtensionSlotLayout(ids: ids)
        if let drag {
            layout.liftedID = drag.extensionID
            layout.gapIndex = drag.gapIndex
        }
        return layout
    }

    private func dragGesture(
        for extensionID: String,
        startIndex: Int,
        order: [String]
    ) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.stripCoordinateSpace))
            .updating($activeDrag) { value, state, _ in
                guard reordering != nil, order.count > 1 else {
                    state = nil
                    return
                }
                let nextGap = gapIndex(
                    startIndex: startIndex, translationX: value.translation.width, count: order.count)
                state = ActiveDrag(
                    extensionID: extensionID,
                    gapIndex: nextGap,
                    translationX: value.translation.width
                )
            }
            .onEnded { value in
                guard let reordering, order.count > 1, order.contains(extensionID) else { return }
                let nextGap = gapIndex(
                    startIndex: startIndex, translationX: value.translation.width, count: order.count)
                let others = order.filter { $0 != extensionID }
                let destination = min(max(nextGap, 0), others.count)
                var nextOrder = others
                nextOrder.insert(extensionID, at: destination)
                guard nextOrder != order else { return }
                let beforeID = destination < others.count ? others[destination] : nil
                reordering.move(extensionID, beforeID)
            }
    }

    private func gapIndex(startIndex: Int, translationX: CGFloat, count: Int) -> Int {
        let pitch = BrowserPinnedExtensionSlotLayout.pitch
        let leadingX = CGFloat(startIndex) * pitch + translationX
        return BrowserPinnedExtensionSlotLayout.slot(at: leadingX, originX: 0, count: count)
    }
}
