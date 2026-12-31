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
        let windowID: UUID
        @Environment(\.browserMacWindows) private var windows

        final class StripView: NSView {
            override func hitTest(_ point: NSPoint) -> NSView? { nil }
        }

        func makeNSView(context: Context) -> NSView {
            let view = StripView()
            // An unclipped view's visible rect can cover the entire window, including the page.
            view.clipsToBounds = true
            return view
        }

        func updateNSView(_ view: NSView, context: Context) {
            hold.view = view
            hold.browserWindow = windows?.window(for: windowID)
        }
    }

    // MARK: - Variables

    private(set) var heldCount: Int?
    @ObservationIgnored weak var view: NSView?
    // In Full Screen the toolbar can live in its own non-key window.
    @ObservationIgnored weak var browserWindow: NSWindow?
    @ObservationIgnored private var pending: (id: UUID, request: UUID)?
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var tracking: NSTrackingArea?

    // MARK: - Initializers

    isolated deinit { stopTracking() }

    // MARK: - Actions - Closing

    /// A page can answer after the pointer has moved. Track the click until the strip changes or dismissal fails.
    @discardableResult
    func clicked(_ id: UUID, event: NSEvent? = NSApp.currentEvent) -> @MainActor (Bool) -> Void {
        guard let event, event.type == .leftMouseUp || event.type == .otherMouseUp,
            let view, let window = view.window, event.window === window,
            view.bounds.contains(view.convert(event.locationInWindow, from: nil)),
            (browserWindow ?? window).isKeyWindow
        else {
            clear()
            return { _ in }
        }
        let request = UUID()
        pending = (id, request)
        if monitor == nil { track(in: view, window: browserWindow ?? window) }
        return { [weak self] closed in
            if !closed, self?.pending?.request == request { self?.clear() }
        }
    }

    func changed(from old: Strip, to new: Strip) {
        guard let id = pending?.id, old.spaceID == new.spaceID,
            new.entries.count > 1, old.entries.count == new.entries.count + 1,
            old.entries.last != id, old.entries.filter({ $0 != id }) == new.entries,
            let view, let window = view.window, (browserWindow ?? window).isKeyWindow,
            view.bounds.contains(view.convert(window.mouseLocationOutsideOfEventStream, from: nil))
        else { return clear() }
        pending = nil
        if heldCount == nil { heldCount = old.entries.count }
    }

    // MARK: - Actions - Tracking

    private func track(in view: NSView, window: NSWindow) {
        let area = NSTrackingArea(
            rect: .zero,
            options: [
                .activeInActiveApp, .mouseEnteredAndExited, .inVisibleRect, .enabledDuringMouseDrag, .assumeInside,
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
        if event.type != .mouseMoved, pending != nil { clear() }
    }

    override func mouseExited(with event: NSEvent) { clear() }

    @objc func clear() {
        guard pending != nil || heldCount != nil else { return }
        pending = nil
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
