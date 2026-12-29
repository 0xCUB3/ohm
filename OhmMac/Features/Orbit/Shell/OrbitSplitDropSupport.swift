import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Split Drop Layout, Preview, Edge Strips & Delegate

enum OrbitSplitDropLayout {
    // MARK: - Static Variables

    static let minimumEdgeThreshold: CGFloat = 56
    static let maximumEdgeThreshold: CGFloat = 120
    static let edgeThresholdRatio: CGFloat = 0.14
    static let minimumPreviewWidth: CGFloat = 140

    // MARK: - Actions

    static func edgeThreshold(forSurfaceWidth surfaceWidth: CGFloat) -> CGFloat {
        guard surfaceWidth > 0 else { return minimumEdgeThreshold }
        return min(maximumEdgeThreshold, max(minimumEdgeThreshold, surfaceWidth * edgeThresholdRatio))
    }

    static func edge(forX x: CGFloat, surfaceWidth: CGFloat) -> HorizontalEdge? {
        guard surfaceWidth > 0 else { return nil }
        let threshold = edgeThreshold(forSurfaceWidth: surfaceWidth)
        if x <= threshold { return .leading }
        if x >= surfaceWidth - threshold { return .trailing }
        return nil
    }

    static func previewPaneWidth(surfaceWidth: CGFloat, currentPaneCount: Int) -> CGFloat {
        let nextPaneCount = max(2, currentPaneCount + 1)
        let totalGap = OrbitTokens.bezel * CGFloat(nextPaneCount - 1)
        let usableWidth = max(1, surfaceWidth - totalGap)
        return max(minimumPreviewWidth, usableWidth / CGFloat(nextPaneCount))
    }
}

struct OrbitSplitDropTargetContext: Equatable {
    let spaceID: UUID
    let profileID: UUID
    let selectedTabID: UUID
    let groupID: UUID?
    let memberTabIDs: [UUID]
}

struct OrbitSplitDropPreviewOverlay: View {
    let edge: HorizontalEdge
    var currentPaneCount: Int = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: OrbitTokens.webViewCornerRadius, style: .continuous)
        GeometryReader { proxy in
            let previewWidth = min(
                proxy.size.width,
                OrbitSplitDropLayout.previewPaneWidth(
                    surfaceWidth: proxy.size.width,
                    currentPaneCount: currentPaneCount
                )
            )
            HStack(spacing: 0) {
                if edge == .trailing { Spacer(minLength: 0) }

                ZStack {
                    shape
                        .fill(Color.accentColor.opacity(0.14))
                        .orbitGlassSurface(in: shape)
                    shape
                        .strokeBorder(Color.accentColor.opacity(0.42), lineWidth: 1.5)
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

/// Thin AppKit `NSView` edge drop strips using `OrbitSplitDropLayout.edgeThreshold(forSurfaceWidth:)`
/// registered for `BrowserTabDragItem`'s JSON `UTType`. Returns `nil` from `hitTest` whenever no tab
/// drag is active so normal clicks, hovers, and scrolls pass straight to `WKWebView`/Chromium.
struct OrbitSplitEdgeDropOverlay: NSViewRepresentable {
    @Binding var activeEdge: HorizontalEdge?
    let captureContext: @MainActor () -> OrbitSplitDropTargetContext?
    let canJoin: @MainActor (BrowserTabDragItem) -> Bool
    let onDropTab: @MainActor (BrowserTabDragItem, OrbitSplitDropTargetContext?, HorizontalEdge) -> Void

    func makeNSView(context: Context) -> EdgeDropHostView {
        EdgeDropHostView(overlay: self)
    }

    func updateNSView(_ view: EdgeDropHostView, context: Context) {
        view.overlay = self
    }

    final class EdgeDropHostView: NSView {
        var overlay: OrbitSplitEdgeDropOverlay
        /// The tab held over an edge, and the split as it was when the tab came in.
        private var held: (item: BrowserTabDragItem, context: OrbitSplitDropTargetContext?, edge: HorizontalEdge)?

        init(overlay: OrbitSplitEdgeDropOverlay) {
            self.overlay = overlay
            super.init(frame: .zero)
            registerForDraggedTypes([NSPasteboard.PasteboardType(UTType.json.identifier)])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        /// The edge `point` is over, in this view's own coordinates.
        private func edge(at point: NSPoint) -> HorizontalEdge? {
            guard bounds.contains(point) else { return nil }
            return OrbitSplitDropLayout.edge(forX: point.x, surfaceWidth: bounds.width)
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let activeItem = OrbitTabDragTracker.shared.activeItem else { return nil }
            guard NSEvent.pressedMouseButtons & 1 != 0 else {
                OrbitTabDragTracker.shared.endDrag()
                return nil
            }
            return overlay.canJoin(activeItem) && edge(at: convert(point, from: superview)) != nil ? self : nil
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            draggingUpdated(sender)
        }

        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            guard let item = held?.item ?? OrbitTabDragTracker.decodeItem(from: sender.draggingPasteboard),
                overlay.canJoin(item), let edge = edge(at: convert(sender.draggingLocation, from: nil))
            else {
                resetHover()
                return []
            }
            let isNewEdge = held?.edge != edge
            held = (item, held.map(\.context) ?? overlay.captureContext(), edge)
            if isNewEdge {
                overlay.activeEdge = edge
                OrbitHaptics.tick()
            }
            return .move
        }

        override func draggingExited(_ sender: NSDraggingInfo?) {
            resetHover()
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            defer { draggingEnded(sender) }
            guard let item = OrbitTabDragTracker.decodeItem(from: sender.draggingPasteboard) ?? held?.item,
                overlay.canJoin(item), let edge = edge(at: convert(sender.draggingLocation, from: nil))
            else { return false }
            overlay.activeEdge = nil
            overlay.onDropTab(item, held?.context ?? overlay.captureContext(), edge)
            return true
        }

        override func draggingEnded(_ sender: NSDraggingInfo) {
            resetHover()
            OrbitTabDragTracker.shared.endDrag()
        }

        private func resetHover() {
            guard held != nil else { return }
            held = nil
            overlay.activeEdge = nil
        }
    }
}
