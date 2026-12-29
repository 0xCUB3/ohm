import AppKit
import SwiftUI

// MARK: - Shared Shell State Helpers

extension BrowserRootModel {
    func orbitActivePeekRequest(in transientBrowsing: BrowserTransientBrowsingCoordinator) -> BrowserPeekRequest? {
        guard let space = browser.shownSpace, !selectedSpaceIsLocked else { return nil }
        let assignment = BrowserSpaceRuntimeAssignment(space: space)
        let selectedTabID = browser.selectedTabID(in: space.id)
        return transientBrowsing.peekRequests.last { $0.assignment == assignment && $0.sourceTabID == selectedTabID }
    }
}

// MARK: - Notices

struct OrbitNoticeToastView: View {
    let notice: BrowserNotice
    let dismiss: () -> Void
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: notice.systemImage).font(.system(size: 12, weight: .semibold))
            Text(verbatim: notice.message).font(.system(size: 12, weight: .medium)).lineLimit(1)
            if let action = notice.action {
                Button(action.title) {
                    action.perform()
                    dismiss()
                }
                .buttonStyle(.borderless).font(.system(size: 12, weight: .semibold))
            }
        }
        .foregroundStyle(.primary).padding(.horizontal, 12).padding(.vertical, 7)
        .orbitFloatingSurface(in: Capsule(), prominence: .pill)
    }
}

// MARK: - Reader Focus Mode

extension Notification.Name {
    static let orbitToggleReaderFocus = Notification.Name("app.ohm.browser.orbitToggleReaderFocus")
    /// Diagnoses the active page through Ask when ready, or opens native Health Settings.
    static let orbitFixThisSite = Notification.Name("app.ohm.browser.orbitFixThisSite")
    /// Opens Settings directly to the native Check Ohm health pane.
    static let orbitOpenHealthCheck = Notification.Name("app.ohm.browser.orbitOpenHealthCheck")
}

struct OrbitDiagnosticsNotificationBridge: ViewModifier {
    let isWindowFocused: Bool
    let onFixSite: () -> Void
    let onOpenHealth: () -> Void

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .orbitFixThisSite)) { _ in
                guard isWindowFocused else { return }
                onFixSite()
            }
            .onReceive(NotificationCenter.default.publisher(for: .orbitOpenHealthCheck)) { _ in
                guard isWindowFocused else { return }
                onOpenHealth()
            }
    }
}

struct OrbitReaderFocusExitPill: View {
    let onExit: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    var body: some View {
        Button(action: onExit) {
            HStack(spacing: 5) {
                Image(systemName: "arrow.down.right.and.arrow.up.left").font(.system(size: 9.5, weight: .semibold))
                Text("Exit Focus").font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(.secondary).padding(.horizontal, 10).padding(.vertical, 4)
            .orbitFloatingSurface(in: Capsule(), prominence: .pill, interactive: true).contentShape(Capsule())
        }
        .buttonStyle(.plain).opacity(isHovered ? 1 : 0)
        .scaleEffect(isHovered || reduceMotion ? 1 : CGFloat(DesignMotion.entranceScale))
        .frame(width: 180, height: OrbitTokens.topbarHeight).contentShape(Rectangle())
        .onHover { hovering in withAnimation(reduceMotion ? nil : OrbitTokens.selectorSpring) { isHovered = hovering } }
        .help("Exit Focus (Esc)").accessibilityIdentifier("orbit-reader-focus-exit")
    }
}

// MARK: - Shell Key Monitor

/// Window-local key and click handling for held `⌃Tab` / `⌃⇧Tab` recent-tab switching. Its clicks come with Control
/// down, which a view takes for a right-click, so they are heard here rather than on the tabs.
struct OrbitShellKeyMonitor: NSViewRepresentable {
    let isPalettePresented: () -> Bool
    let allowsTabSwitcher: Bool
    let switcher: OrbitQuickTabSwitcherController
    let recentItems: () -> [RecentTabItem]
    let onCommitRecent: (RecentTabItem) -> Void
    func makeNSView(context: Context) -> MonitorView { MonitorView(monitor: self) }
    func updateNSView(_ view: MonitorView, context: Context) { view.monitor = self }
    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.stop() }

    /// Whether `event` belongs to its window's switcher, which the app's own shortcuts then leave it to. AppKit runs
    /// event monitors in no set order, so whichever hears a key first asks.
    static func claims(_ event: NSEvent) -> Bool {
        event.window.flatMap(MonitorView.shown.object(forKey:))?.claims(event) == true
    }

    final class MonitorView: OrbitEventMonitorView {
        private static let tabKeyCode: UInt16 = 48
        private static let escapeKeyCode: UInt16 = 53
        private static let returnKeyCodes: Set<UInt16> = [36, 76]
        private static let (leftArrowKeyCode, rightArrowKeyCode): (UInt16, UInt16) = (123, 124)
        fileprivate static let shown = NSMapTable<NSWindow, MonitorView>.weakToWeakObjects()
        var monitor: OrbitShellKeyMonitor
        override var events: NSEvent.EventTypeMask { [.keyDown, .flagsChanged, .leftMouseDown] }
        init(monitor: OrbitShellKeyMonitor) {
            self.monitor = monitor
            super.init(frame: .zero)
        }
        @available(*, unavailable) required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
            if let window {
                Self.shown.setObject(self, forKey: window)
                center.addObserver(
                    self, selector: #selector(resignKey), name: NSWindow.didResignKeyNotification, object: window)
            }
        }
        @objc private func resignKey() { monitor.switcher.cancel() }
        override func handle(_ event: NSEvent) -> Bool {
            guard let window, event.window === window else { return false }
            let switcher = monitor.switcher
            if event.type == .leftMouseDown {
                guard switcher.isActive else { return false }
                guard switcher.chooseHovered() else {
                    switcher.cancel()
                    return false
                }
                commit()
                return true
            }
            guard event.type == .keyDown else {
                if !event.modifierFlags.contains(.control), switcher.isActive { commit() }
                return false
            }
            guard window.isKeyWindow else { return false }
            let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
            if switcher.isActive {
                if event.keyCode == Self.tabKeyCode, modifiers.contains(.control) {
                    switcher.advance(backward: modifiers.contains(.shift))
                    return true
                }
                if [Self.leftArrowKeyCode, Self.rightArrowKeyCode].contains(event.keyCode) {
                    let isRightToLeft = NSApp.userInterfaceLayoutDirection == .rightToLeft
                    switcher.advance(backward: (event.keyCode == Self.leftArrowKeyCode) != isRightToLeft)
                    return true
                }
                if Self.returnKeyCodes.contains(event.keyCode) {
                    commit()
                    return true
                }
                switcher.cancel()
                return event.keyCode == Self.escapeKeyCode
            }
            return opensSwitcher(event, in: window)
                && switcher.begin(with: monitor.recentItems(), backward: modifiers.contains(.shift))
        }
        fileprivate func claims(_ event: NSEvent) -> Bool {
            guard let window, event.window === window, window.isKeyWindow else { return false }
            return monitor.switcher.isActive || opensSwitcher(event, in: window) && monitor.recentItems().count > 1
        }
        private func opensSwitcher(_ event: NSEvent, in window: NSWindow) -> Bool {
            let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
            return event.keyCode == Self.tabKeyCode && (modifiers == .control || modifiers == [.control, .shift])
                && OrbitKeyMonitorRepresentable.canHandleKeyEvent(event, in: window)
                && !monitor.isPalettePresented() && monitor.allowsTabSwitcher && !event.isARepeat
        }
        private func commit() { if let item = monitor.switcher.commit() { monitor.onCommitRecent(item) } }
    }
}
