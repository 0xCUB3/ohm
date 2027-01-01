import AppKit
import SwiftUI

/// Exact visual, geometric, and motion tokens for Orbit on macOS.
///
/// Treats the browser window as a single sheet of frosted atmospheric glass
/// framing the rounded webpage with uniform 5 pt geometry and zero heavy borders.
enum OrbitTokens {
    // MARK: - Geometry

    /// Uniform outer frosted glass bezel on every non-chrome edge, and inter-pane gap in Split View.
    static let bezel: CGFloat = 5
    /// Exact Topbar header band height (`5 pt` top + `30 pt` controls + `5 pt` bottom).
    static let topbarHeight: CGFloat = 40
    static let inset: CGFloat = 16
    /// Uniform height for Topbar & Sidebar controls and tab pills.
    static let controlHeight: CGFloat = 30
    /// Continuous corner radius for active/hovered tab pills.
    static let tabCornerRadius: CGFloat = 8
    /// Continuous corner radius for compact icon buttons and Space Picker pill.
    static let controlCornerRadius: CGFloat = 6
    /// Continuous corner radius of the borderless Orbit window.
    static let windowCornerRadius: CGFloat = 14
    /// Continuous concentric corner radius for WebView cards (`windowCornerRadius - bezel`).
    static let webViewCornerRadius: CGFloat = windowCornerRadius - bezel
    /// Unified continuous corner radius for every floating card (Peek, Command Bar, popovers).
    static let floatCornerRadius: CGFloat = 12
    /// Continuous corner radius of Favorites tiles in Sidebar mode.
    static let favoriteTileRadius: CGFloat = 10
    /// The band the window's buttons are centered in, as tall as the window's toolbar.
    static let titlebarHeight: CGFloat = 52
    /// A control in that band, as large as the window toolbar's own.
    static let titlebarControlSize: CGFloat = if #available(macOS 26, *) { 36 } else { controlHeight }

    // MARK: - Compact Strip

    /// The strip under the compact tabs, as flat as Safari's.
    static func compactTrack(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.09)
    }

    /// A compact tab under the pointer.
    static func compactHover(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? Color.white.opacity(0.05) : Color.black.opacity(0.05)
    }

    /// The selected compact tab under the pointer.
    static func compactSelectedHover(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? Color.white.opacity(0.025) : Color.black.opacity(0.025)
    }

    /// The line between the pinned tabs and the others.
    static let compactPinDivider = Color.black.opacity(0.3)

    // MARK: - Motion

    static let morphSpring = OhmMotion.morph
    static let hoverFade = OhmMotion.hoverFade
    static let tabMotion = OhmMotion.tabs
    static let paneMotion = OhmMotion.chrome
    static let microSpring = OhmMotion.micro
    static let sidebarOpenSpring = OhmMotion.chrome
    static let selectorSpring = OhmMotion.micro
    static let floatAppearSpring = OhmMotion.chrome
    static let floatDismissSpring = OhmMotion.micro
    static let findBarAppearSpring = OhmMotion.chrome
    static let findBarDismissSpring = OhmMotion.micro
    static let disclosureSpring = OhmMotion.chrome

    // MARK: - Atmospheric Glass Palette

    /// Disabled / unavailable control opacity.
    static let inactiveControlOpacity: Double = 0.35

    /// Hover fill for icon buttons, idle tabs, and `+ New Tab` (retained for callers outside Shell/).
    static func hoverFill(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06)
    }

    /// Ambient shadow under each rounded WebView card (retained for callers outside Shell/).
    static func webCardShadow(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? Color.black.opacity(0.30) : Color.black.opacity(0.10)
    }

    /// Quiet recessed fill for sidebar and sheet search/address pills.
    static func fieldFill(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.05)
    }

    /// Hovered recessed fill for sidebar and sheet search/address pills.
    static func fieldHover(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.08)
    }

    /// Quiet single hairline stroke for recessed search/address pills.
    static func fieldLine(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? Color.white.opacity(0.05) : Color.black.opacity(0.05)
    }
}

// MARK: - Transitions & Elevation

extension AnyTransition {
    static func orbitFluidPop(anchor: UnitPoint = .center) -> AnyTransition {
        .scale(scale: OhmMotion.entranceScale, anchor: anchor).combined(with: .opacity)
    }
}

/// How far a floating surface stands off the page: a two-stage shadow pairing a wide ambient halo with a crisp contact shadow.
enum OrbitElevationProminence {
    case commandBar
    case popover
    case pill
}

extension View {
    /// Soft vertical progressive edge fade for scrollable chrome lists so items dissolve
    /// naturally beneath headers and footers instead of hard-clipping.
    func orbitScrollEdgeFade(top: CGFloat = 10, bottom: CGFloat = 14) -> some View {
        mask {
            VStack(spacing: 0) {
                if top > 0 {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: top)
                }
                Color.black
                if bottom > 0 {
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: bottom)
                }
            }
        }
    }

    /// The same fade across the sides of a row that scrolls sideways.
    func orbitScrollEdgeFade(leading: CGFloat, trailing: CGFloat) -> some View {
        mask {
            HStack(spacing: 0) {
                if leading > 0 {
                    LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                        .frame(width: leading)
                }
                Color.black
                if trailing > 0 {
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: trailing)
                }
            }
        }
    }

    /// Window-scoped Escape monitor that ignores IME composition, sheets, modals,
    /// non-key windows, and modified key presses.
    func orbitEscapeMonitor(
        isActive: Bool,
        shouldHandle: @escaping @MainActor () -> Bool = { true },
        perform: @escaping @MainActor () -> Void
    ) -> some View {
        orbitKeyMonitor(
            isActive: isActive,
            keyCodes: [53],
            modifiers: [],
            shouldHandle: shouldHandle,
            perform: perform
        )
    }

    /// Window-scoped key monitor that ignores IME composition, sheets, modals,
    /// non-key windows, and unrelated modifier combinations.
    func orbitKeyMonitor(
        isActive: Bool,
        keyCodes: Set<UInt16>,
        modifiers: NSEvent.ModifierFlags,
        shouldHandle: @escaping @MainActor () -> Bool = { true },
        perform: @escaping @MainActor () -> Void
    ) -> some View {
        background {
            OrbitKeyMonitorRepresentable(
                isActive: isActive,
                keyCodes: keyCodes,
                modifiers: modifiers,
                shouldHandle: shouldHandle,
                perform: perform
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// Consistent subtle hairline rim around floating surfaces.
    func orbitHairlineRim<S: InsettableShape>(in shape: S) -> some View {
        overlay {
            shape
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
    }
}

/// Hears the events of the window it is in for as long as it is in one, and takes no clicks itself.
@MainActor
class OrbitEventMonitorView: NSView {
    private var eventMonitor: Any?

    var events: NSEvent.EventTypeMask { [] }

    isolated deinit { stop() }

    /// Hears `event`, and answers whether it goes no further.
    func handle(_ event: NSEvent) -> Bool { false }

    func stop() {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        guard window != nil else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) == true } ? nil : event
        }
    }
}

struct OrbitKeyMonitorRepresentable: NSViewRepresentable {
    @MainActor
    static func canHandleKeyEvent(_ event: NSEvent, in window: NSWindow) -> Bool {
        event.window === window
            && window.isKeyWindow
            && window.attachedSheet == nil
            && NSApp.modalWindow == nil
            && (window.firstResponder as? NSTextInputClient)?.hasMarkedText() != true
    }

    let isActive: Bool
    let keyCodes: Set<UInt16>
    let modifiers: NSEvent.ModifierFlags
    let shouldHandle: @MainActor () -> Bool
    let perform: @MainActor () -> Void

    func makeNSView(context: Context) -> MonitorView { MonitorView(monitor: self) }

    func updateNSView(_ view: MonitorView, context: Context) { view.monitor = self }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.stop() }

    final class MonitorView: OrbitEventMonitorView {
        var monitor: OrbitKeyMonitorRepresentable

        override var events: NSEvent.EventTypeMask { .keyDown }

        init(monitor: OrbitKeyMonitorRepresentable) {
            self.monitor = monitor
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func handle(_ event: NSEvent) -> Bool {
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                .subtracting([.capsLock, .numericPad, .function])
            guard monitor.isActive, monitor.keyCodes.contains(event.keyCode), modifiers == monitor.modifiers,
                let window, OrbitKeyMonitorRepresentable.canHandleKeyEvent(event, in: window), monitor.shouldHandle()
            else { return false }
            monitor.perform()
            return true
        }
    }
}

/// Subtle zero-overhead Force Touch trackpad haptics for tactile chrome state shifts.
@MainActor
enum OrbitHaptics {
    static func alignment() {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    static func tick() {
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
    }
}
