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

// MARK: - Notices

struct OrbitNoticeToastView: View {
    let notice: BrowserNotice
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: notice.systemImage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.primary)
            Text(verbatim: notice.message)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
            if let action = notice.action {
                Button(action.title) {
                    action.perform()
                    dismiss()
                }
                .buttonStyle(.borderless)
                .font(.system(size: 12, weight: .semibold))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .orbitFloatingSurface(in: Capsule(), prominence: .pill)
    }
}

// MARK: - Reader Focus Mode

extension Notification.Name {
    /// Toggles Orbit's Reader Focus Mode. Pass a window ID as the object to
    /// name one window; with none, the focused window answers.
    static let orbitToggleReaderFocus = Notification.Name("app.ohm.browser.orbitToggleReaderFocus")
}

/// Hover-revealed way out of Reader Focus Mode, completely invisible until the
/// pointer enters the quiet top-center hover band.
struct OrbitReaderFocusExitPill: View {
    let onExit: () -> Void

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
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .orbitFloatingSurface(in: Capsule(), prominence: .pill, interactive: true)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(isHovered ? 1 : 0)
        .scaleEffect(isHovered || reduceMotion ? 1 : CGFloat(DesignMotion.entranceScale))
        .frame(width: 180, height: OrbitTokens.topbarHeight)
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : OrbitTokens.selectorSpring) { isHovered = hovering }
        }
        .help("Exit Focus (Esc)")
        .accessibilityIdentifier("orbit-reader-focus-exit")
    }
}

// MARK: - Shell Key Monitor

/// Window-local key handling for held `⌃Tab` / `⌃⇧Tab` recent-tab switching:
/// further Tabs cycle it, releasing Control commits, and Escape cancels.
/// Private windows and locked Spaces keep the plain command.
/// Never acts during IME composition, behind a sheet or app-modal window, or while the palette is up.
struct OrbitShellKeyMonitor: NSViewRepresentable {
    let isPalettePresented: () -> Bool
    let allowsTabSwitcher: Bool
    let switcher: OrbitQuickTabSwitcherController
    let recentItems: () -> [RecentTabItem]
    let onCommitRecent: (RecentTabItem) -> Void

    func makeNSView(context: Context) -> MonitorView { MonitorView(monitor: self) }

    func updateNSView(_ view: MonitorView, context: Context) { view.monitor = self }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.stop() }

    final class MonitorView: OrbitEventMonitorView {
        private static let tabKeyCode: UInt16 = 48
        private static let escapeKeyCode: UInt16 = 53

        var monitor: OrbitShellKeyMonitor

        override var events: NSEvent.EventTypeMask { [.keyDown, .flagsChanged] }

        init(monitor: OrbitShellKeyMonitor) {
            self.monitor = monitor
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
            // Losing key (Mission Control, another app) ends a held switch without switching.
            guard let window else { return }
            center.addObserver(
                self, selector: #selector(resignKey), name: NSWindow.didResignKeyNotification, object: window)
        }

        // MARK: - Actions - Keys

        @objc private func resignKey() { monitor.switcher.cancel() }

        override func handle(_ event: NSEvent) -> Bool {
            guard let window, event.window === window else { return false }
            let switcher = monitor.switcher
            guard event.type == .keyDown else {
                if !event.modifierFlags.contains(.control), switcher.isActive, let item = switcher.commit() {
                    monitor.onCommitRecent(item)
                }
                return false
            }
            guard window.isKeyWindow else { return false }
            let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])

            // While a switch is held, Tab cycles, Escape cancels, and any other key ends it.
            if switcher.isActive {
                if event.keyCode == Self.tabKeyCode, modifiers.contains(.control) {
                    switcher.advance(backward: modifiers.contains(.shift))
                    return true
                }
                switcher.cancel()
                return event.keyCode == Self.escapeKeyCode
            }

            let isTab =
                event.keyCode == Self.tabKeyCode && (modifiers == .control || modifiers == [.control, .shift])
            return isTab
                && OrbitKeyMonitorRepresentable.canHandleKeyEvent(event, in: window) && !monitor.isPalettePresented()
                && monitor.allowsTabSwitcher && !event.isARepeat
                && switcher.begin(with: monitor.recentItems(), backward: modifiers.contains(.shift))
        }
    }
}
