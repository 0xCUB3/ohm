import AppKit
import SwiftUI

// MARK: - Shared Shell State Helpers

extension BrowserRootModel {
    func orbitActivePeekRequest(in transientBrowsing: BrowserTransientBrowsingCoordinator) -> BrowserPeekRequest? {
        guard let space = browser.shownSpace, !selectedSpaceIsLocked else { return nil }
        let spaceAssignment = BrowserSpaceRuntimeAssignment(space: space)
        let selectedTabID = browser.selectedTabID(in: space.id)
        return transientBrowsing.peekRequests.last {
            $0.assignment == spaceAssignment && $0.sourceTabID == selectedTabID
        }
    }
}

// MARK: - Self-Contained Key-Window Focus Bridge & Notice Toast

struct OrbitWindowFocusBridge: NSViewRepresentable {
    @Binding var isFocused: Bool

    func makeNSView(context: Context) -> FocusView {
        FocusView { focused in
            if isFocused != focused { isFocused = focused }
        }
    }

    func updateNSView(_ nsView: FocusView, context: Context) {
        nsView.onChange = { focused in
            if isFocused != focused { isFocused = focused }
        }
    }

    static func dismantleNSView(_ nsView: FocusView, coordinator: ()) {
        nsView.stopObserving()
    }

    @MainActor
    final class FocusView: NSView {
        var onChange: (Bool) -> Void
        private var observers: [NSObjectProtocol] = []

        init(onChange: @escaping (Bool) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow !== window { stopObserving() }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopObserving()
            guard let window else { return }
            onChange(window.isKeyWindow)
            let names: [Notification.Name] = [
                NSWindow.didBecomeKeyNotification,
                NSWindow.didResignKeyNotification,
            ]
            observers = names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, let window = self.window else { return }
                        self.onChange(window.isKeyWindow)
                    }
                }
            }
        }

        func stopObserving() {
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
            observers.removeAll()
        }
    }
}

struct OrbitNoticeToastView: View {
    let notice: BrowserNotice
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: notice.systemImage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(OrbitTokens.primaryInk(for: colorScheme))
            Text(verbatim: notice.message)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(OrbitTokens.primaryInk(for: colorScheme))
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .orbitGlassSurface(in: Capsule())
        .orbitHairlineRim(in: Capsule())
        .orbitElevatedShadow(colorScheme: colorScheme, prominence: .pill)
    }
}

struct OrbitAskDrawerCard: View {
    let width: CGFloat
    @Binding var boundThreadID: UUID?
    let isPresented: Bool
    let isPalettePresented: Bool
    let isEscapeClaimed: Bool
    let onOpenSettings: (BrowserSettingsDestination?) -> Void
    let onExpandToFullTab: () -> Void
    let onCloseDrawer: () -> Void

    @State private var drawerAnchor = DrawerAnchorBox()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        OrbitAskTabView(
            boundThreadID: $boundThreadID,
            isDrawerPresented: isPresented,
            onOpenSettings: onOpenSettings,
            onExpandToFullTab: onExpandToFullTab,
            onCloseDrawer: onCloseDrawer
        )
        .frame(width: width)
        .frame(maxHeight: .infinity)
        .background {
            OrbitDrawerAnchorView { view in
                drawerAnchor.view = view
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .orbitEscapeMonitor(
            isActive: isPresented,
            shouldHandle: {
                guard !isPalettePresented, !isEscapeClaimed,
                    let anchor = drawerAnchor.view,
                    let win = anchor.window,
                    let responderView = win.firstResponder as? NSView
                else { return false }
                // Verify the focused responder lies geometrically inside this Ask Drawer card
                // so WKWebView modals, video, autocomplete, and the selection card keep Escape.
                return anchor.convert(anchor.bounds, to: nil)
                    .intersects(responderView.convert(responderView.bounds, to: nil))
            },
            perform: onCloseDrawer
        )
        .background {
            if colorScheme == .dark {
                OrbitVisualEffectRepresentable(material: .sidebar, blendingMode: .withinWindow, state: .active)
            } else {
                Color(nsColor: .controlBackgroundColor)
            }
        }
        // Concentric with the adjacent web card so the two read as one native surface family without shadow bleed.
        .clipShape(RoundedRectangle(cornerRadius: OrbitTokens.webViewCornerRadius, style: .continuous))
        .orbitHairlineRim(cornerRadius: OrbitTokens.webViewCornerRadius)
        .shadow(color: OrbitTokens.webCardShadow(for: colorScheme), radius: 4, y: 1)
        .accessibilityIdentifier("orbit-ask-drawer")
    }
}

@MainActor
private final class DrawerAnchorBox {
    weak var view: NSView?
}

private struct OrbitDrawerAnchorView: NSViewRepresentable {
    let onAttach: @MainActor (NSView) -> Void

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        onAttach(view)
        return view
    }

    func updateNSView(_ nsView: AnchorView, context: Context) {
        onAttach(nsView)
    }

    @MainActor
    final class AnchorView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

// MARK: - Reader Focus Mode

extension Notification.Name {
    /// Toggles Orbit's Reader Focus Mode. Pass a window ID as the object to
    /// name one window; with none, the focused window answers.
    static let orbitToggleReaderFocus = Notification.Name("app.ohm.browser.orbitToggleReaderFocus")
}

/// The subtle floating way out of Reader Focus Mode, quiet until the pointer reaches it.
struct OrbitReaderFocusExitPill: View {
    let onExit: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        Button(action: onExit) {
            HStack(spacing: 5) {
                Image(systemName: "arrow.down.right.and.arrow.up.left")
                    .font(.system(size: 9.5, weight: .semibold))
                Text("Exit Focus")
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(OrbitTokens.secondaryInk(for: colorScheme))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .orbitGlassSurface(in: Capsule(), interactive: true)
            .orbitHairlineRim(in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(isHovered ? 1 : 0.55)
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : OrbitTokens.selectorSpring) { isHovered = hovering }
        }
        .help("Exit Focus (Esc)")
        .accessibilityIdentifier("orbit-reader-focus-exit")
    }
}

// MARK: - Shell Key Monitor

/// Window-local key handling for Orbit's shell:
/// - Held `⌃Tab` / `⌃⇧Tab` opens the recent-tab switcher, further Tabs cycle it, and releasing
///   Control commits; Escape cancels. Private windows and locked Spaces keep the plain command.
/// - `⌃⌘R` toggles Reader Focus Mode (`⇧⌘R` stays Reload from Origin); Escape leaves it.
/// Never acts during IME composition, behind a sheet or app-modal window, or while the palette is up.
struct OrbitShellKeyMonitor: NSViewRepresentable {
    let isPalettePresented: Bool
    let isReaderFocusMode: Bool
    let isEdgePeekVisible: Bool
    /// Something else in the shell (the selection card) owns Escape right now.
    let isEscapeClaimed: Bool
    let allowsTabSwitcher: Bool
    let switcher: OrbitQuickTabSwitcherController
    let recentItems: () -> [RecentTabItem]
    let onCommitRecent: (RecentTabItem) -> Void
    let onToggleReaderFocus: () -> Void
    let onDismissEdgePeek: () -> Void

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        update(view)
        return view
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        update(nsView)
    }

    static func dismantleNSView(_ nsView: MonitorView, coordinator: ()) {
        nsView.stop()
    }

    private func update(_ view: MonitorView) {
        view.isPalettePresented = isPalettePresented
        view.isReaderFocusMode = isReaderFocusMode
        view.isEdgePeekVisible = isEdgePeekVisible
        view.isEscapeClaimed = isEscapeClaimed
        view.allowsTabSwitcher = allowsTabSwitcher
        view.switcher = switcher
        view.recentItems = recentItems
        view.onCommitRecent = onCommitRecent
        view.onToggleReaderFocus = onToggleReaderFocus
        view.onDismissEdgePeek = onDismissEdgePeek
    }

    @MainActor
    final class MonitorView: NSView {
        private static let tabKeyCode: UInt16 = 48
        private static let escapeKeyCode: UInt16 = 53
        private static let readerFocusModifiers: NSEvent.ModifierFlags = [.command, .control]

        var isPalettePresented = false
        var isReaderFocusMode = false
        var isEdgePeekVisible = false
        var isEscapeClaimed = false
        var allowsTabSwitcher = false
        weak var switcher: OrbitQuickTabSwitcherController?
        var recentItems: (() -> [RecentTabItem])?
        var onCommitRecent: ((RecentTabItem) -> Void)?
        var onToggleReaderFocus: (() -> Void)?
        var onDismissEdgePeek: (() -> Void)?

        private var monitors: [Any] = []
        private var observers: [NSObjectProtocol] = []

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard let window else { return }

            if let keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
                let keyCode = event.keyCode
                let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
                let windowNumber = event.windowNumber
                let isARepeat = event.isARepeat
                let key = event.charactersIgnoringModifiers?.lowercased()
                let handled = MainActor.assumeIsolated {
                    guard let self else { return false }
                    return self.handleKeyDown(
                        keyCode: keyCode,
                        modifiers: modifiers,
                        windowNumber: windowNumber,
                        isARepeat: isARepeat,
                        key: key
                    )
                }
                return handled ? nil : event
            } {
                monitors.append(keyMonitor)
            }

            if let flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged]) { [weak self] event in
                let windowNumber = event.windowNumber
                let hasControl = event.modifierFlags.contains(.control)
                MainActor.assumeIsolated {
                    guard let self, let win = self.window, win.windowNumber == windowNumber else { return }
                    if !hasControl { self.commitSwitcher() }
                }
                return event
            } {
                monitors.append(flagsMonitor)
            }

            // Losing key (Mission Control, another app) ends a held switch without switching.
            observers.append(
                NotificationCenter.default.addObserver(
                    forName: NSWindow.didResignKeyNotification, object: window, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let switcher = self?.switcher else { return }
                        switcher.cancel()
                    }
                })
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { stop() }
            super.viewWillMove(toWindow: newWindow)
        }

        func stop() {
            for monitor in monitors { NSEvent.removeMonitor(monitor) }
            monitors.removeAll()
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            observers.removeAll()
        }

        // MARK: - Actions - Keys

        private func handleKeyDown(
            keyCode: UInt16,
            modifiers: NSEvent.ModifierFlags,
            windowNumber: Int,
            isARepeat: Bool,
            key: String?
        ) -> Bool {
            guard let win = window, win.windowNumber == windowNumber, win.isKeyWindow else { return false }
            let isSwitching = switcher?.isActive == true

            // While a switch is held, Tab cycles, Escape cancels, and any other key ends it.
            if isSwitching {
                if keyCode == Self.tabKeyCode, modifiers.contains(.control) {
                    switcher?.advance(backward: modifiers.contains(.shift))
                    return true
                }
                switcher?.cancel()
                return keyCode == Self.escapeKeyCode
            }

            guard OrbitKeyMonitorRepresentable.canHandleKeyEvent(in: win, windowNumber: windowNumber),
                !isPalettePresented
            else { return false }

            if keyCode == Self.tabKeyCode, modifiers == .control || modifiers == [.control, .shift] {
                guard allowsTabSwitcher, !isARepeat, let switcher,
                    switcher.begin(with: recentItems?() ?? [], backward: modifiers.contains(.shift))
                else { return false }
                return true
            }

            if modifiers == Self.readerFocusModifiers, key == "r" {
                onToggleReaderFocus?()
                return true
            }

            if isEdgePeekVisible, keyCode == Self.escapeKeyCode, modifiers.isEmpty, !isEscapeClaimed {
                onDismissEdgePeek?()
                return true
            }

            if isReaderFocusMode, keyCode == Self.escapeKeyCode, modifiers.isEmpty, !isEscapeClaimed {
                onToggleReaderFocus?()
                return true
            }
            return false
        }

        private func commitSwitcher() {
            guard let switcher, switcher.isActive else { return }
            if let item = switcher.commit() { onCommitRecent?(item) }
        }
    }
}
