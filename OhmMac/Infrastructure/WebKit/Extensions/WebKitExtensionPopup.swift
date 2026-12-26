import AppKit

/// WebKit supplies the NSPopover and its content, so Ohm cannot present it with ohmPopover.
/// The one popup of an extension WebKit shows. A click on the icon it came
/// from closes it, as a second click on any toolbar button's popover does.
@MainActor
final class WebKitExtensionPopup {
    // MARK: - Variables

    private weak var popover: NSPopover?
    private weak var window: NSWindow?
    private var extensionID: String?
    /// The click that closed the popup on its way to the icon, which must not
    /// open it again.
    private var closing: (extensionID: String, event: Int)?
    /// WebKit owns the popover and its delegate, so this only listens.
    private var closes: NSObjectProtocol?

    // MARK: - Actions - Showing

    func show(_ popover: NSPopover, of extensionID: String, from source: (view: NSView, rect: NSRect)) {
        close()
        self.popover = popover
        self.extensionID = extensionID
        window = source.view.window
        popover.behavior = .transient
        closes = NotificationCenter.default.addObserver(
            forName: NSPopover.willCloseNotification, object: popover, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.closed() }
        }
        popover.show(
            relativeTo: source.rect, of: source.view, preferredEdge: source.view.isFlipped ? .maxY : .minY)
    }

    /// Whether running `extensionID` closes the popup it shows, or follows the
    /// click that just did.
    func closes(_ extensionID: String) -> Bool {
        defer { closing = nil }
        if let popover, popover.isShown, self.extensionID == extensionID {
            close()
            return true
        }
        guard let closing, let event = NSApp.currentEvent, event.type == .leftMouseUp else { return false }
        return closing == (extensionID, event.eventNumber)
    }

    func shown(in window: NSWindow?) -> String? {
        popover?.isShown == true && self.window === window ? extensionID : nil
    }

    func close() { popover?.close() }

    private func closed() {
        if let extensionID, let event = NSApp.currentEvent, event.type == .leftMouseDown {
            closing = (extensionID, event.eventNumber)
        }
        extensionID = nil
        if let closes { NotificationCenter.default.removeObserver(closes) }
        closes = nil
    }
}
