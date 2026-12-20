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
    @State private var draggingID: String?
    @State private var gapIndex: Int?
    @State private var dragTranslationX: CGFloat = 0
    @State private var pendingOrder: [String]?

    var body: some View {
        let ordered = orderedActions
        let order = ordered.map(\.id)
        let layout = slotLayout(for: order)
        let tiles = ordered.enumerated().map { index, action in
            let isDragged = draggingID == action.id
            return (
                id: action.id,
                view: BrowserPinnedExtensionActionButton(
                    action: action,
                    perform: { perform(action, $0) },
                    prepare: { prepare(action) },
                    presentMenu: { presentMenu(action, $0) },
                    isCarrying: draggingID != nil
                )
                .scaleEffect(isDragged && !reduceMotion ? 1.06 : 1)
                .offset(x: isDragged ? dragTranslationX : 0)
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
            .scrollDisabled(draggingID != nil)
        }
        .onChange(of: actions.map(\.id)) { _, ids in
            if let pendingOrder, pendingOrder == ids || Set(pendingOrder) != Set(ids) {
                self.pendingOrder = nil
            }
            if let draggingID, !ids.contains(draggingID) {
                clearDrag()
            }
        }
        .onChange(of: spaceID) { _, _ in
            pendingOrder = nil
            clearDrag()
        }
        .onDisappear {
            clearDrag()
        }
    }

    // MARK: - Actions - Reordering

    /// The tiles in the order the strip shows: the engine's, or the one a
    /// release made while the engine has yet to report it.
    private var orderedActions: [BrowserExtensionActionPresentation] {
        guard reordering != nil, let pendingOrder else { return actions }
        let byID = Dictionary(actions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let reordered = pendingOrder.compactMap { byID[$0] }
        return reordered.count == actions.count ? reordered : actions
    }

    /// The row's slots for `ids`, with the gap a tile carried from this strip
    /// holds open.
    private func slotLayout(for ids: [String]) -> BrowserPinnedExtensionSlotLayout {
        var layout = BrowserPinnedExtensionSlotLayout(ids: ids)
        if reordering != nil, let draggingID, let gapIndex {
            layout.liftedID = draggingID
            layout.gapIndex = gapIndex
        }
        return layout
    }

    private func dragGesture(
        for extensionID: String,
        startIndex: Int,
        order: [String]
    ) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.stripCoordinateSpace))
            .onChanged { value in
                guard reordering != nil else { return }
                let pitch = BrowserPinnedExtensionSlotLayout.pitch
                let leadingX = CGFloat(startIndex) * pitch + value.translation.width
                let nextGap = BrowserPinnedExtensionSlotLayout.slot(
                    at: leadingX, originX: 0, count: order.count)
                draggingID = extensionID
                dragTranslationX = value.translation.width
                gapIndex = nextGap
            }
            .onEnded { _ in
                defer { clearDrag() }
                guard let reordering, draggingID == extensionID, let gapIndex else { return }
                let others = order.filter { $0 != extensionID }
                let destination = min(max(gapIndex, 0), others.count)
                var nextOrder = others
                nextOrder.insert(extensionID, at: destination)
                guard nextOrder != order else { return }
                let beforeID = destination < others.count ? others[destination] : nil
                pendingOrder = nextOrder
                reordering.move(extensionID, beforeID)
            }
    }

    private func clearDrag() {
        draggingID = nil
        gapIndex = nil
        dragTranslationX = 0
    }
}
