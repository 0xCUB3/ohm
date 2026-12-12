import AppKit
import Observation
import SwiftUI

/// Window-scoped presentation state for Orbit's unified Command Palette and inline Ask sheet.
@MainActor
@Observable
final class OrbitCommandPaletteController {
    var isPresented: Bool = false
    var initialAskMode: Bool = false
    var opensInNewTab: Bool = false
    var query: String = ""
    var activeAskThreadID: UUID?
    var isShowingAskSheet: Bool = false

    /// Incremented on every open/mode switch so the native text field reclaims focus reliably.
    private(set) var focusRevision: Int = 0
    /// Preferred host device for Ask when a linked Mac is online; `nil` targets this Mac.
    var selectedAskHostID: UUID? = nil

    func open(askMode: Bool = false, opensInNewTab: Bool = false, initialQuery: String = "") {
        initialAskMode = askMode
        self.opensInNewTab = opensInNewTab
        query = initialQuery
        if !isShowingAskSheet || !askMode {
            isShowingAskSheet = false
            activeAskThreadID = nil
        }
        isPresented = true
        focusRevision &+= 1
    }

    func presentAskThread(_ threadID: UUID) {
        initialAskMode = true
        opensInNewTab = false
        query = ""
        activeAskThreadID = threadID
        isShowingAskSheet = true
        isPresented = true
        focusRevision &+= 1
    }

    func dismiss() {
        isPresented = false
        // Keep query/mode intact during the brief dismiss fade so the placeholder never flashes;
        // `open(...)` and `presentAskThread(...)` always reset them cleanly on next open.
    }
}

/// Window-scoped local NSEvent monitor that detects a clean double-tap of the Option (`⌥⌥`) key
/// without interfering with Option-modified shortcuts (`⌥←`, `⌥e`, etc.) or leaking across windows.
@MainActor
final class OrbitOptionDoubleTapMonitor {
    private static let maximumHoldDuration: TimeInterval = 0.35
    private static let maximumDoubleTapInterval: TimeInterval = 0.40
    private static let relevantModifiers: NSEvent.ModifierFlags = [.option, .command, .control, .shift]

    private weak var window: NSWindow?
    private var monitor: Any?
    private var onDoubleTap: (@MainActor () -> Void)?

    private var optionDownTimestamp: TimeInterval?
    private var lastCleanReleaseTimestamp: TimeInterval?
    private var interruptedByKey = false

    func start(window: NSWindow?, onDoubleTap: @escaping @MainActor () -> Void) {
        stop()
        guard let window else { return }
        self.window = window
        self.onDoubleTap = onDoubleTap
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            MainActor.assumeIsolated {
                self?.handle(event)
            }
            return event
        }
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        window = nil
        onDoubleTap = nil
        reset()
    }

    isolated deinit {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    private func handle(_ event: NSEvent) {
        guard let window, window.isKeyWindow, event.window === window else {
            reset()
            return
        }

        if event.type == .keyDown {
            interruptedByKey = true
            optionDownTimestamp = nil
            lastCleanReleaseTimestamp = nil
            return
        }

        guard event.type == .flagsChanged else { return }
        let flags = event.modifierFlags.intersection(Self.relevantModifiers)

        if flags == [.option] {
            if optionDownTimestamp == nil {
                optionDownTimestamp = event.timestamp
                interruptedByKey = false
            }
            return
        }

        if flags.isEmpty {
            guard let downTime = optionDownTimestamp else { return }
            optionDownTimestamp = nil
            let holdDuration = event.timestamp - downTime
            guard !interruptedByKey, holdDuration <= Self.maximumHoldDuration else {
                lastCleanReleaseTimestamp = nil
                interruptedByKey = false
                return
            }

            if let previousRelease = lastCleanReleaseTimestamp,
                event.timestamp - previousRelease <= Self.maximumDoubleTapInterval
            {
                reset()
                onDoubleTap?()
            } else {
                lastCleanReleaseTimestamp = event.timestamp
            }
            return
        }

        // Another modifier (⌘, ⌃, ⇧) was pressed alongside or instead of Option.
        reset()
    }

    private func reset() {
        optionDownTimestamp = nil
        lastCleanReleaseTimestamp = nil
        interruptedByKey = false
    }
}

/// Invisible NSView anchor that scopes an `OrbitOptionDoubleTapMonitor` to the enclosing `NSWindow`.
struct OrbitOptionDoubleTapHost: NSViewRepresentable {
    let onDoubleTap: @MainActor () -> Void

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.onDoubleTap = onDoubleTap
        return view
    }

    func updateNSView(_ nsView: AnchorView, context: Context) {
        nsView.onDoubleTap = onDoubleTap
    }

    static func dismantleNSView(_ nsView: AnchorView, coordinator: ()) {
        nsView.stopMonitoring()
    }

    final class AnchorView: NSView {
        var onDoubleTap: (@MainActor () -> Void)? {
            didSet { rebindMonitor() }
        }

        private let monitor = OrbitOptionDoubleTapMonitor()

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            rebindMonitor()
        }

        func stopMonitoring() {
            monitor.stop()
        }

        private func rebindMonitor() {
            guard let window, let onDoubleTap else {
                monitor.stop()
                return
            }
            monitor.start(window: window, onDoubleTap: onDoubleTap)
        }
    }
}

extension View {
    /// Attaches a window-scoped double-tap Option (`⌥⌥`) detector to this view's enclosing window.
    func orbitOptionDoubleTap(perform action: @escaping @MainActor () -> Void) -> some View {
        background(
            OrbitOptionDoubleTapHost(onDoubleTap: action)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        )
    }
}
