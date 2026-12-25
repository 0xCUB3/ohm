import AppKit
import OhmCore

/// When the person last used each page, from the app's own events: keys, clicks and scrolling, which no agent's input
/// makes on either engine. Only while an agent works does it listen, and it keeps when a view was used, never what
/// was typed or where.
@MainActor
final class OhmPersonActivity {
    // MARK: - Types

    private struct Use {
        weak var view: NSView?
        weak var window: NSWindow?
        var isAskPane: Bool
        var at: ContinuousClock.Instant
    }

    // MARK: - Static Variables

    /// How long after their last touch the person still counts as using a page.
    static let pause: Duration = .milliseconds(1200)
    private static let events: NSEvent.EventTypeMask = [
        .keyDown, .scrollWheel, .leftMouseDown, .rightMouseDown, .otherMouseDown, .magnify, .swipe,
    ]

    // MARK: - Variables

    private var monitor: Any?
    private var uses: [Use] = []

    // MARK: - Actions - Listening

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: Self.events) { [weak self] event in
            MainActor.assumeIsolated { self?.note(event) }
            return event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        uses.removeAll()
    }

    /// When the person last used `page` (or typed in the Ask pane beside it), or nil when they haven't.
    func lastUse(of page: BrowserPage) -> ContinuousClock.Instant? {
        let pageWindow = page.nativeView.window
        return uses.last { use in
            guard let view = use.view else { return false }
            return view.isDescendant(of: page.nativeView)
                || (use.isAskPane && pageWindow != nil && use.window === pageWindow)
        }?.at
    }

    // MARK: - Mutators

    private func note(_ event: NSEvent) {
        guard let window = event.window else { return }
        let view =
            event.type == .keyDown
            ? window.firstResponder as? NSView
            : window.contentView.flatMap {
                $0.hitTest($0.superview?.convert(event.locationInWindow, from: nil) ?? .zero)
            }
        guard let view else { return }
        let isAskPane = event.type == .keyDown && view is OrbitAskComposerNSTextView
        uses.removeAll { $0.view == nil || $0.view === view }
        uses.append(Use(view: view, window: window, isAskPane: isAskPane, at: .now))
        if uses.count > 16 { uses.removeFirst() }
    }
}
