import AppKit
import SwiftUI

/// Keeps the next close button under the pointer for a run of closes in one strip.
@MainActor
@Observable
final class OrbitTabCloseHold: NSResponder {
    // MARK: - Types

    struct Strip: Equatable {
        let spaceID: UUID
        let entries: [UUID]
    }

    struct Anchor: NSViewRepresentable {
        let hold: OrbitTabCloseHold

        final class StripView: NSView {
            override func hitTest(_ point: NSPoint) -> NSView? { nil }
        }

        func makeNSView(context: Context) -> NSView {
            let view = StripView()
            // An unclipped view's visible rect can cover the entire window, including the page.
            view.clipsToBounds = true
            return view
        }

        func updateNSView(_ view: NSView, context: Context) { hold.view = view }
    }

    // MARK: - Variables

    private(set) var heldCount: Int?
    @ObservationIgnored weak var view: NSView?
    @ObservationIgnored private var click: (id: UUID, event: NSEvent)?
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var tracking: NSTrackingArea?

    // MARK: - Initializers

    isolated deinit { stopTracking() }

    // MARK: - Actions - Closing

    func clicked(_ id: UUID) {
        guard let event = NSApp.currentEvent, event.type == .leftMouseUp || event.type == .otherMouseUp else { return }
        click = (id, event)
    }

    /// A canceled close must not arm a later keyboard or background removal of the same tab.
    func changed(from old: Strip, to new: Strip) {
        defer { click = nil }
        guard let click, click.event === NSApp.currentEvent, let view, let window = view.window,
            window.isKeyWindow, click.event.window === window,
            view.bounds.contains(view.convert(window.mouseLocationOutsideOfEventStream, from: nil))
        else { return clear() }
        update(from: old, to: new, clicked: click.id)
    }

    func update(from old: Strip, to new: Strip, clicked id: UUID?) {
        guard old.spaceID == new.spaceID, new.entries.count > 1, old.entries.count == new.entries.count + 1,
            let id, old.entries.last != id, old.entries.filter({ $0 != id }) == new.entries
        else { return clear() }
        guard heldCount == nil else { return }
        heldCount = old.entries.count
        if let view, let window = view.window { track(in: view, window: window) }
    }

    // MARK: - Actions - Tracking

    private func track(in view: NSView, window: NSWindow) {
        let area = NSTrackingArea(
            rect: .zero,
            options: [
                .activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect, .enabledDuringMouseDrag, .assumeInside,
            ],
            owner: self)
        view.addTrackingArea(area)
        tracking = area
        NotificationCenter.default.addObserver(
            self, selector: #selector(clear), name: NSWindow.didResignKeyNotification, object: window)
        NotificationCenter.default.addObserver(
            self, selector: #selector(clear), name: NSApplication.didResignActiveNotification, object: nil)
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return event
        }
    }

    func handle(_ event: NSEvent) {
        guard event.type != .keyDown, let view, event.window === view.window,
            view.bounds.contains(view.convert(event.locationInWindow, from: nil))
        else { return clear() }
    }

    override func mouseExited(with event: NSEvent) { clear() }

    @objc func clear() {
        click = nil
        guard heldCount != nil else { return }
        heldCount = nil
        stopTracking()
    }

    private func stopTracking() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let tracking { view?.removeTrackingArea(tracking) }
        monitor = nil
        tracking = nil
        NotificationCenter.default.removeObserver(self)
    }
}
