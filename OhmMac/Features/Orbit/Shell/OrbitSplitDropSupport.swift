import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Split Drop Preview & Overlay

struct OrbitSplitDropPreviewOverlay: View {
    let edge: HorizontalEdge
    let currentPaneCount: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: OrbitTokens.webViewCornerRadius, style: .continuous)
        GeometryReader { proxy in
            let gaps = OrbitTokens.bezel * CGFloat(currentPaneCount)
            let previewWidth = max(0, proxy.size.width - gaps) / CGFloat(currentPaneCount + 1)
            HStack(spacing: 0) {
                if edge == .trailing { Spacer(minLength: 0) }

                ZStack {
                    OrbitDropHighlight(shape: shape).orbitGlassSurface(in: shape)
                    VStack(spacing: 6) {
                        Image(systemName: currentPaneCount > 1 ? "rectangle.split.3x1" : "rectangle.split.2x1")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(.primary)
                        Text(currentPaneCount > 1 ? "Add Split Pane" : "Open in Split")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.primary)
                    }
                }
                .padding(8)
                .frame(width: previewWidth)
                .frame(maxHeight: .infinity)
                .transition(
                    reduceMotion
                        ? .opacity
                        : .orbitFluidPop(
                            anchor: edge == .leading ? .leading : .trailing, appearBlur: 3, dismissBlur: 4)
                )

                if edge == .leading { Spacer(minLength: 0) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Takes a tab dragged over the page: the half it is over is the side it opens on. An AppKit view, as the page's own
/// would take the drag from SwiftUI. It is out of the way of clicks and scrolls unless a tab that can join is dragged.
struct OrbitSplitDropOverlay: NSViewRepresentable {
    @Binding var edge: HorizontalEdge?
    /// The tab, split and panes on show, which a drop joins only if they are the ones it came in over.
    let target: @MainActor () -> [UUID?]
    let canJoin: @MainActor (BrowserTabDragItem) -> Bool
    let onDropTab: @MainActor (BrowserTabDragItem, HorizontalEdge) -> Bool

    func makeNSView(context: Context) -> DropView { DropView(overlay: self) }
    func updateNSView(_ view: DropView, context: Context) { view.overlay = self }

    final class DropView: NSView {
        // MARK: - Variables

        var overlay: OrbitSplitDropOverlay
        private var enteredTarget: [UUID?] = []

        // MARK: - Initializers

        init(overlay: OrbitSplitDropOverlay) {
            self.overlay = overlay
            super.init(frame: .zero)
            registerForDraggedTypes([NSPasteboard.PasteboardType(UTType.json.identifier)])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        // MARK: - Actions - Dragging

        override func hitTest(_ point: NSPoint) -> NSView? {
            let tracker = OrbitTabDragTracker.shared
            guard NSEvent.pressedMouseButtons & 1 != 0 else {
                if tracker.isDragging { tracker.endDrag() }
                return nil
            }
            // A press has yet to drag anything.
            if !tracker.isDragging, NSApp.currentEvent?.type == .leftMouseDown { tracker.endDrag() }
            guard let item = tracker.draggedItem, overlay.canJoin(item) else { return nil }
            return super.hitTest(point)
        }

        private func drop(for sender: NSDraggingInfo) -> (item: BrowserTabDragItem, edge: HorizontalEdge)? {
            guard let item = OrbitTabDragTracker.shared.item(on: sender.draggingPasteboard),
                overlay.target() == enteredTarget, overlay.canJoin(item)
            else { return nil }
            return (item, convert(sender.draggingLocation, from: nil).x < bounds.midX ? .leading : .trailing)
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            enteredTarget = overlay.target()
            return draggingUpdated(sender)
        }

        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            let edge = drop(for: sender)?.edge
            if overlay.edge != edge {
                overlay.edge = edge
                if edge != nil { OrbitHaptics.tick() }
            }
            return edge == nil ? [] : .move
        }

        override func draggingExited(_ sender: NSDraggingInfo?) { overlay.edge = nil }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            defer { draggingEnded(sender) }
            return drop(for: sender).map { overlay.onDropTab($0.item, $0.edge) } ?? false
        }

        override func draggingEnded(_ sender: NSDraggingInfo) {
            overlay.edge = nil
            OrbitTabDragTracker.shared.endDrag()
        }
    }
}
