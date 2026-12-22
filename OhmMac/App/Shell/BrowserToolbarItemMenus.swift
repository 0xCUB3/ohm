import AppKit

/// Shows a toolbar control's own menu on a right-click. A toolbar people can
/// customize answers one anywhere in the title bar with its own menu, ahead
/// of the menus its items give and those of the controls vertical tabs keep
/// beneath it.
@MainActor
final class BrowserToolbarItemMenus {
    // MARK: - Variables

    private var monitor: Any?

    // MARK: - Initializers

    init() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { event in
            guard event.type == .rightMouseDown || event.modifierFlags.contains(.control) else { return event }
            return MainActor.assumeIsolated { Self.showMenu(for: event) } ? nil : event
        }
    }

    // MARK: - Actions - Menus

    /// Shows the menu of the control under the pointer, and answers whether
    /// it has one.
    private static func showMenu(for event: NSEvent) -> Bool {
        for root in titleBarViews(of: event) {
            guard let superview = root.superview else { continue }
            var view = root.hitTest(superview.convert(event.locationInWindow, from: nil))
            // A page shows its menu itself, for what lies under the pointer.
            if let page = view, BrowserWebHostView.isPageContent(page) {
                if event.type == .rightMouseDown {
                    page.rightMouseDown(with: event)
                } else {
                    page.mouseDown(with: event)
                }
                return true
            }
            while let current = view {
                if let menu = current.menu(for: event) {
                    NSMenu.popUpContextMenu(menu, with: event, for: current)
                    return true
                }
                view = current === root ? nil : current.superview
            }
        }
        return false
    }

    /// What may hold the control `event` is over, in the title bar of a
    /// browser window: its toolbar's items, which a full screen window shows
    /// in a window of their own, then its content beneath the title bar.
    private static func titleBarViews(of event: NSEvent) -> [NSView] {
        let windows = NSApp.windows.compactMap { $0 as? BrowserMacWindow }
        let items = windows.flatMap { $0.toolbar?.visibleItems ?? [] }.compactMap(\.view)
            .filter { $0.window === event.window }
        guard let window = windows.first(where: { $0 === event.window }), let content = window.contentView,
            event.locationInWindow.y > window.contentLayoutRect.maxY
        else { return items }
        return items + [content]
    }
}
