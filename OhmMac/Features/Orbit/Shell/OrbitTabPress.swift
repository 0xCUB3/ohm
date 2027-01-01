import AppKit
import SwiftUI

/// The strip tracks a press even when selection replaces the button with the address field.
struct OrbitTabPress: ViewModifier {
    // MARK: - Variables

    /// The tab, or nil for an address field that shows none.
    let tab: TabStateModel?
    let click: @MainActor () -> Void
    @Environment(OrbitTabStripDrag.self) private var drag: OrbitTabStripDrag?
    @Environment(\.isEnabled) private var isEnabled

    // MARK: - Body

    func body(content: Content) -> some View {
        content.overlay {
            if let drag, let tab, isEnabled {
                OrbitTabPressArea { drag.press(tab, with: $0, click: click) }.accessibilityHidden(true)
            }
        }
    }

    // MARK: - Actions - Selection

    /// Leave modified clicks to their usual handlers.
    static func selectsOnPress(_ event: NSEvent) -> Bool {
        event.type == .leftMouseDown && event.modifierFlags.isDisjoint(with: [.command, .shift, .option, .control])
    }
}

/// Tracks a strip press on mouse-down. The sidebar also needs the release unless SwiftUI takes over the drag.
struct OrbitTabPressArea: NSViewRepresentable {
    // MARK: - Types

    final class PressView: NSView {
        var sidebarRelease: (@MainActor () -> Void)?
        var press: @MainActor (NSEvent) -> Void = { _ in }

        /// The toolbar would move the window by it.
        override var mouseDownCanMoveWindow: Bool { false }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent, event.type == .leftMouseDown,
                !event.modifierFlags.contains(.control)
            else { return nil }
            // Modified sidebar clicks must reach the SwiftUI button underneath.
            if sidebarRelease != nil, !OrbitTabPress.selectsOnPress(event) { return nil }
            return super.hitTest(point)
        }

        // Sidebar drags belong to SwiftUI. A gesture competing for the press would prevent them from starting.
        override func mouseDown(with event: NSEvent) {
            press(event)
            if sidebarRelease != nil { super.mouseDown(with: event) }
        }

        override func mouseDragged(with event: NSEvent) {
            if sidebarRelease != nil { super.mouseDragged(with: event) }
        }

        override func mouseUp(with event: NSEvent) {
            guard let sidebarRelease else { return }
            sidebarRelease()
            super.mouseUp(with: event)
        }
    }

    // MARK: - Variables

    var sidebarRelease: (@MainActor () -> Void)?
    let press: @MainActor (NSEvent) -> Void

    // MARK: - Actions

    func makeNSView(context: Context) -> PressView { PressView() }

    func updateNSView(_ view: PressView, context: Context) {
        view.sidebarRelease = sidebarRelease
        view.press = press
    }
}

/// Takes a tab that a drag brings over a strip, which makes room for it as it does for its own.
struct OrbitTabStripDrop: DropDelegate {
    // MARK: - Variables

    let drag: OrbitTabStripDrag

    private var item: BrowserTabDragItem? { OrbitTabDragTracker.shared.draggedItem }

    // MARK: - Actions - Dropping

    func validateDrop(info: DropInfo) -> Bool { item != nil }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: item.map(drag.hover) == true ? .move : .cancel)
    }

    func dropExited(info: DropInfo) { drag.unhover() }

    func performDrop(info: DropInfo) -> Bool { item.map(drag.drop) ?? false }
}

/// What a tab looks like once it has left its strip.
struct OrbitTabDragImage: View {
    // MARK: - Static Variables

    private static let size = CGSize(width: 180, height: 30)
    private static let margin: CGFloat = 6

    // MARK: - Variables

    let title: String
    let icon: NSImage?
    @Environment(\.colorScheme) private var colorScheme

    // MARK: - Body

    var body: some View {
        HStack(spacing: OrbitSidebarMetrics.iconSpacing) {
            Group {
                if let icon { Image(nsImage: icon).resizable() } else { Image(systemName: "globe") }
            }
            .frame(width: OrbitSidebarMetrics.iconSize, height: OrbitSidebarMetrics.iconSize)
            Text(verbatim: title).font(OrbitSidebarMetrics.titleFont).lineLimit(1)
        }
        .padding(.horizontal, OrbitSidebarMetrics.rowInset)
        .frame(width: Self.size.width, height: Self.size.height)
        .background { Capsule().fill(OrbitGround.raised(for: colorScheme)) }
        .overlay { Capsule().strokeBorder(.separator, lineWidth: 0.5) }
        .padding(Self.margin)
    }

    // MARK: - Actions - Rendering

    @MainActor
    static func render(_ tab: TabStateModel, in model: BrowserRootModel) -> NSImage {
        let state = model.browser.core.state
        let icon = state.favicons.icon(of: tab.id).flatMap {
            OrbitFaviconCache.shared.image(for: $0, targetPoints: OrbitSidebarMetrics.iconSize)
        }
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let renderer = ImageRenderer(
            content: OrbitTabDragImage(title: tab.listedTitle(in: state), icon: icon)
                .environment(\.colorScheme, isDark ? .dark : .light))
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        return renderer.nsImage ?? NSImage(size: size)
    }
}
