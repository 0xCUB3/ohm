import AppKit
import Observation
import SwiftUI

/// Window-scoped presentation state for Orbit's minimal two-mode Command Bar (`Search` | `Ask`).
@MainActor
@Observable
final class OrbitCommandPaletteController {
    var isPresented: Bool = false
    var mode: OrbitCommandBarMode = .search
    var opensInNewTab: Bool = false
    var query: String = ""
    /// Preserved Ask draft kept across Esc and outside-click dismissal until submitted or cleared.
    private(set) var askDraft: String = ""
    /// Whether an Ask dispatch attaches the active web page as context (toggleable in the Ask footer).
    var attachesActivePage: Bool = true
    /// Preferred host device for Ask when a linked Mac is online; `nil` targets this Mac.
    var selectedAskHostID: UUID? = nil

    /// Incremented on every open/mode change so the native text field reclaims focus reliably.
    private(set) var focusRevision: Int = 0
    /// True only when opened with prefilled text (such as `⌘L` editing the current URL).
    private(set) var selectAllOnFocus: Bool = false

    @ObservationIgnored private weak var previousResponder: NSResponder?
    @ObservationIgnored private weak var previousWindow: NSWindow?
    @ObservationIgnored private weak var paletteTextField: NSTextField?

    func setPaletteTextField(_ field: NSTextField?) {
        paletteTextField = field
    }

    func open(
        mode explicitMode: OrbitCommandBarMode? = nil,
        canUseAsk: Bool = true,
        defaultMode: OrbitCommandBarMode = BrowserDeviceAppearanceStore.shared.defaultCommandBarMode,
        opensInNewTab: Bool = false,
        initialQuery: String = "",
        attachPage: Bool = true
    ) {
        if !isPresented {
            previousWindow = NSApp.keyWindow
            let responder = previousWindow?.firstResponder
            previousResponder = (responder as? NSTextView)?.delegate as? NSControl ?? responder
        }
        let requested = explicitMode ?? defaultMode
        let resolvedMode: OrbitCommandBarMode = (requested == .ask && !canUseAsk) ? .search : requested
        if isPresented && mode == .ask {
            askDraft = query
        }
        mode = resolvedMode
        self.opensInNewTab = opensInNewTab
        if initialQuery.isEmpty && resolvedMode == .ask {
            query = askDraft
            selectAllOnFocus = false
        } else {
            query = initialQuery
            selectAllOnFocus = !initialQuery.isEmpty
        }
        attachesActivePage = attachPage
        isPresented = true
        focusRevision &+= 1
    }

    /// Clears the preserved Ask draft (called on submit).
    func clearAskDraft() {
        askDraft = ""
        if mode == .ask {
            query = ""
        }
    }

    /// Clears both the preserved Ask draft and any live query (including text tabbed from Ask
    /// into Search) when the active Space changes or locks so drafts cannot leak across Spaces.
    func resetForSpaceChange() {
        askDraft = ""
        query = ""
        selectAllOnFocus = false
    }

    /// Switches explicitly between `.search` and `.ask` without mutating the user's typed query.
    func setMode(_ next: OrbitCommandBarMode, canUseAsk: Bool) {
        let resolved: OrbitCommandBarMode = (next == .ask && !canUseAsk) ? .search : next
        guard resolved != mode else { return }
        if mode == .ask {
            askDraft = query
        } else if resolved == .ask && query.isEmpty && !askDraft.isEmpty {
            query = askDraft
        }
        mode = resolved
        selectAllOnFocus = false
        focusRevision &+= 1
    }

    /// Two-way `Tab` mode switch (`Search <-> Ask`) without mutating `query`.
    /// Returns `false` when Ask is unavailable or when browsing `>` commands.
    @discardableResult
    func toggleMode(canUseAsk: Bool) -> Bool {
        guard canUseAsk else { return false }
        if mode == .search && query.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(">") {
            return false
        }
        let next = mode.toggled
        if mode == .ask {
            askDraft = query
        } else if next == .ask && query.isEmpty && !askDraft.isEmpty {
            query = askDraft
        }
        mode = next
        selectAllOnFocus = false
        focusRevision &+= 1
        return true
    }

    func dismiss(restoreFocus: Bool = true) {
        if mode == .ask {
            askDraft = query
        }
        let window = previousWindow
        let responder = previousResponder
        let field = paletteTextField
        previousWindow = nil
        previousResponder = nil
        isPresented = false

        guard restoreFocus,
            let window,
            window.isKeyWindow,
            window.attachedSheet == nil,
            NSApp.modalWindow == nil,
            let responder
        else { return }
        let responderInWindow = (responder === window) || ((responder as? NSView)?.window === window)
        guard responderInWindow else { return }
        let current = window.firstResponder
        let focusIsInPaletteOrNil =
            current == nil
            || current === window
            || (field != nil && (current === field || current === field?.currentEditor()))
        guard focusIsInPaletteOrNil else { return }
        window.makeFirstResponder(responder)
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
        guard let window else {
            stop()
            return
        }
        if self.window === window, monitor != nil {
            self.onDoubleTap = onDoubleTap
            return
        }
        stop()
        self.window = window
        self.onDoubleTap = onDoubleTap
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            MainActor.assumeIsolated {
                self?.handle(event)
            }
            return event
        }
    }

    func updateCallback(_ onDoubleTap: @escaping @MainActor () -> Void) {
        self.onDoubleTap = onDoubleTap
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
            didSet {
                if let onDoubleTap {
                    monitor.updateCallback(onDoubleTap)
                }
            }
        }

        private let monitor = OrbitOptionDoubleTapMonitor()
        private weak var boundWindow: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window !== boundWindow else { return }
            boundWindow = window
            guard let window, let onDoubleTap else {
                monitor.stop()
                return
            }
            monitor.start(window: window, onDoubleTap: onDoubleTap)
        }

        func stopMonitoring() {
            boundWindow = nil
            monitor.stop()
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
