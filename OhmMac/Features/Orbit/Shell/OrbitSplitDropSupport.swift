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
    @Environment(\.colorScheme) private var colorScheme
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
                        Image(systemName: "rectangle.split.2x1")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(OrbitTokens.primaryInk(for: colorScheme))
                        Text("Open in Split")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(OrbitTokens.primaryInk(for: colorScheme))
                    }
                }
                .padding(8)
                .frame(width: previewWidth)
                .frame(maxHeight: .infinity)
                .transition(
                    reduceMotion
                        ? .opacity
                        : .orbitFluidPop(
                            anchor: edge == .leading ? .leading : .trailing,
                            appearScale: CGFloat(DesignMotion.entranceScale),
                            dismissScale: CGFloat(DesignMotion.entranceScale),
                            appearBlur: 3,
                            dismissBlur: 4
                        )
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
    let isEnabled: Bool
    @Binding var activeEdge: HorizontalEdge?
    let captureContext: @MainActor () -> OrbitSplitDropTargetContext?
    @Binding var activeContext: OrbitSplitDropTargetContext?
    let canJoin: @MainActor (BrowserTabDragItem) -> Bool
    let onDropTab: @MainActor (BrowserTabDragItem, OrbitSplitDropTargetContext?, HorizontalEdge) -> Void

    func makeNSView(context: Context) -> EdgeDropHostView {
        let view = EdgeDropHostView()
        update(view)
        return view
    }

    func updateNSView(_ nsView: EdgeDropHostView, context: Context) {
        update(nsView)
    }

    private func update(_ view: EdgeDropHostView) {
        let wasEnabled = view.isEnabled
        view.isEnabled = isEnabled
        view.captureContext = captureContext
        view.canJoin = canJoin
        view.onHoverEdgeChanged = { edge, capturedContext in
            if activeEdge != edge {
                activeEdge = edge
                if edge != nil { OrbitHaptics.tick() }
            }
            activeContext = edge != nil ? capturedContext : nil
        }
        view.onDropTab = { item, capturedContext, edge in
            activeEdge = nil
            activeContext = nil
            onDropTab(item, capturedContext, edge)
        }
        if wasEnabled && !isEnabled {
            view.clearHoverState()
        }
    }

    @MainActor
    final class EdgeDropHostView: NSView {
        var isEnabled = false
        var captureContext: (() -> OrbitSplitDropTargetContext?)?
        var canJoin: ((BrowserTabDragItem) -> Bool)?
        var onHoverEdgeChanged: ((HorizontalEdge?, OrbitSplitDropTargetContext?) -> Void)?
        var onDropTab: ((BrowserTabDragItem, OrbitSplitDropTargetContext?, HorizontalEdge) -> Void)?

        private var capturedItem: BrowserTabDragItem?
        private var capturedContext: OrbitSplitDropTargetContext?
        private var lastHoveredEdge: HorizontalEdge?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            registerForDraggedTypes([NSPasteboard.PasteboardType(UTType.json.identifier)])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        private func edge(forWindowPoint point: NSPoint) -> HorizontalEdge? {
            let local = convert(point, from: nil)
            guard bounds.contains(local) else { return nil }
            return OrbitSplitDropLayout.edge(forX: local.x, surfaceWidth: bounds.width)
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard isEnabled, let activeItem = OrbitTabDragTracker.shared.activeItem else { return nil }
            guard NSEvent.pressedMouseButtons & 1 != 0 else {
                OrbitTabDragTracker.shared.endDrag()
                return nil
            }
            guard canJoin?(activeItem) == true else { return nil }
            let local = convert(point, from: superview)
            guard bounds.contains(local),
                OrbitSplitDropLayout.edge(forX: local.x, surfaceWidth: bounds.width) != nil
            else { return nil }
            return self
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            updateDrag(sender, reuseCaptured: false)
        }

        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            updateDrag(sender, reuseCaptured: true)
        }

        private func updateDrag(_ sender: NSDraggingInfo, reuseCaptured: Bool) -> NSDragOperation {
            let sourceItem = reuseCaptured ? capturedItem : nil
            guard isEnabled,
                let item = sourceItem ?? OrbitTabDragTracker.decodeItem(from: sender.draggingPasteboard),
                canJoin?(item) == true,
                let targetEdge = edge(forWindowPoint: sender.draggingLocation)
            else {
                resetHover()
                return []
            }
            if sourceItem == nil {
                capturedItem = item
                capturedContext = captureContext?()
            }
            if lastHoveredEdge != targetEdge {
                lastHoveredEdge = targetEdge
                onHoverEdgeChanged?(targetEdge, capturedContext)
            }
            return .move
        }

        override func draggingExited(_ sender: NSDraggingInfo?) {
            resetHover()
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            defer {
                resetHover()
                OrbitTabDragTracker.shared.endDrag()
            }
            guard isEnabled,
                let item = OrbitTabDragTracker.decodeItem(from: sender.draggingPasteboard) ?? capturedItem,
                canJoin?(item) == true,
                let targetEdge = edge(forWindowPoint: sender.draggingLocation)
            else { return false }
            let targetContext = capturedContext ?? captureContext?()
            onDropTab?(item, targetContext, targetEdge)
            return true
        }

        override func draggingEnded(_ sender: NSDraggingInfo) {
            resetHover()
            OrbitTabDragTracker.shared.endDrag()
        }

        func clearHoverState() {
            resetHover()
        }

        private func resetHover() {
            let hadState = capturedItem != nil || capturedContext != nil || lastHoveredEdge != nil
            capturedItem = nil
            capturedContext = nil
            lastHoveredEdge = nil
            if hadState {
                onHoverEdgeChanged?(nil, nil)
            }
        }
    }
}

struct OrbitSplitDropDelegate: DropDelegate {
    let isEnabled: Bool
    let surfaceWidth: CGFloat
    @Binding var activeEdge: HorizontalEdge?
    @Binding var activeContext: OrbitSplitDropTargetContext?
    let captureContext: @MainActor () -> OrbitSplitDropTargetContext?
    let canJoin: @MainActor (BrowserTabDragItem) -> Bool
    let onDropTab: @MainActor (BrowserTabDragItem, OrbitSplitDropTargetContext?, HorizontalEdge) -> Void

    private func edge(for location: CGPoint) -> HorizontalEdge? {
        guard isEnabled else { return nil }
        return OrbitSplitDropLayout.edge(forX: location.x, surfaceWidth: surfaceWidth)
    }

    @MainActor
    private func validatedDragItem() -> BrowserTabDragItem? {
        guard let item = OrbitTabDragTracker.decodeItem(from: NSPasteboard(name: .drag)),
            canJoin(item)
        else { return nil }
        return item
    }

    func validateDrop(info: DropInfo) -> Bool {
        guard isEnabled, info.hasItemsConforming(to: [.json]) else { return false }
        return MainActor.assumeIsolated { validatedDragItem() != nil }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let nextEdge = edge(for: info.location)
        if nextEdge != activeEdge {
            activeEdge = nextEdge
            activeContext = nextEdge != nil ? MainActor.assumeIsolated { captureContext() } : nil
            if nextEdge != nil {
                MainActor.assumeIsolated { OrbitHaptics.tick() }
            }
        }
        return DropProposal(operation: nextEdge != nil ? .move : .cancel)
    }

    func dropExited(info: DropInfo) {
        activeEdge = nil
        activeContext = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        let targetEdge = edge(for: info.location) ?? activeEdge
        let capturedContext = activeContext ?? MainActor.assumeIsolated { captureContext() }
        activeEdge = nil
        activeContext = nil
        guard let targetEdge,
            let provider = info.itemProviders(for: [.json]).first
        else { return false }

        let onDropTab = self.onDropTab
        let _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.json.identifier) { data, _ in
            guard let data,
                let item = try? JSONDecoder().decode(BrowserTabDragItem.self, from: data)
            else { return }
            Task { @MainActor in
                onDropTab(item, capturedContext, targetEdge)
                OrbitTabDragTracker.shared.endDrag()
            }
        }
        return true
    }
}
