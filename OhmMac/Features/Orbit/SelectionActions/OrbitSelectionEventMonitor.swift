import AppKit
import SwiftUI

/// Watches the window for events that may have made or left a selection in
/// one page. It takes no clicks and keeps none from the page.
struct OrbitSelectionEventMonitor: NSViewRepresentable {
    // MARK: - Variables

    let pageView: NSView
    /// The actions on show, in this view's coordinates, or null.
    let actionsFrame: CGRect
    /// Where the page's own view lies in this view.
    let onPageFrame: (CGRect) -> Void
    /// The pointer or the keyboard may have selected text. The keyboard's
    /// selection may still be growing.
    let onSelect: (_ settling: Bool) -> Void
    /// The pointer went down anywhere but on the actions.
    let onPress: () -> Void

    // MARK: - Actions - Hosting

    func makeNSView(context: Context) -> MonitorView { MonitorView(monitor: self) }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.monitor = self
        view.reportPageFrame()
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.stop() }

    // MARK: - Monitor View

    final class MonitorView: NSView {
        // MARK: - Static Variables

        private static let selectionKeys: Set<NSEvent.SpecialKey> = [
            .leftArrow, .rightArrow, .upArrow, .downArrow, .home, .end, .pageUp, .pageDown,
        ]
        /// How far the pointer moves before a press is a drag.
        private static let dragDistance: CGFloat = 4

        // MARK: - Variables

        var monitor: OrbitSelectionEventMonitor
        private var eventMonitor: Any?
        /// Where a press on the page began, until the button comes up.
        private var pressOrigin: CGPoint?
        private var reportedPageFrame = CGRect.null

        override var isFlipped: Bool { true }

        // MARK: - Initializers

        init(monitor: OrbitSelectionEventMonitor) {
            self.monitor = monitor
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        // MARK: - Actions - Events

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .keyDown]) {
                [weak self] event in
                MainActor.assumeIsolated { self?.observe(event) }
                return event
            }
        }

        override func layout() {
            super.layout()
            reportPageFrame()
        }

        func stop() {
            if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
            eventMonitor = nil
            pressOrigin = nil
        }

        func reportPageFrame() {
            guard window != nil, monitor.pageView.window === window else { return }
            let frame = monitor.pageView.convert(monitor.pageView.bounds, to: self)
            guard frame != reportedPageFrame else { return }
            reportedPageFrame = frame
            DispatchQueue.main.async { [weak self] in self?.monitor.onPageFrame(frame) }
        }

        private func observe(_ event: NSEvent) {
            guard let window, event.window === window else { return }
            switch event.type {
            case .leftMouseDown:
                guard !monitor.actionsFrame.contains(convert(event.locationInWindow, from: nil)) else { return }
                pressOrigin = isOverPage(event) ? event.locationInWindow : nil
                monitor.onPress()
            case .leftMouseUp:
                guard let origin = pressOrigin else { return }
                pressOrigin = nil
                let end = event.locationInWindow
                let selects =
                    hypot(end.x - origin.x, end.y - origin.y) > Self.dragDistance || event.clickCount > 1
                    || event.modifierFlags.contains(.shift)
                if selects { monitor.onSelect(false) }
            default:
                guard let responder = window.firstResponder as? NSView, responder.isDescendant(of: monitor.pageView),
                    selectsText(event)
                else { return }
                monitor.onSelect(true)
            }
        }

        private func isOverPage(_ event: NSEvent) -> Bool {
            guard let content = window?.contentView else { return false }
            let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
            return content.hitTest(point)?.isDescendant(of: monitor.pageView) == true
        }

        private func selectsText(_ event: NSEvent) -> Bool {
            if event.modifierFlags.contains(.shift), let key = event.specialKey {
                return Self.selectionKeys.contains(key)
            }
            return event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command
                && event.charactersIgnoringModifiers == "a"
        }
    }
}
