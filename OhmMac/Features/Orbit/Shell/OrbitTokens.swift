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
    /// Continuous corner radius for the floating Peek card.
    static let peekCornerRadius: CGFloat = floatCornerRadius
    /// Continuous corner radius of Favorites tiles in Sidebar mode.
    static let favoriteTileRadius: CGFloat = 10
    /// Horizontal spacer width reserved for the three native traffic light buttons.
    static let trafficLightsSpacerWidth: CGFloat = 70
    /// The band the window's buttons are centered in beside a vertical sidebar.
    static let titlebarHeight: CGFloat = 52
    /// What the window's buttons and the sidebar's take from that band.
    static let windowControlsWidth: CGFloat = trafficLightsSpacerWidth + 16 + controlHeight

    // MARK: - Motion

    // Movement belongs to the window; controls answer a little faster.
    static let morphSpring = Animation.spring(duration: 0.22, bounce: 0)
    /// What the pointer brings up on a tab, such as its close button.
    static let hoverFade = Animation.easeInOut(duration: 0.15)
    /// Tabs opening, closing and trading places, in every layout.
    static let tabMotion = Animation.smooth(duration: 0.28)
    /// What changes with a sidebar that opens or closes, for as long as AppKit takes to move one. Anything longer has
    /// the page's pane laid out again and again once the sidebar is still.
    static let paneMotion = Animation.easeInOut(duration: 0.23)
    static let microSpring = Animation.spring(duration: 0.13, bounce: 0)
    static let sidebarOpenSpring = morphSpring
    static let selectorSpring = microSpring
    static let floatAppearSpring = morphSpring
    static let floatDismissSpring = microSpring
    static let findBarAppearSpring = morphSpring
    static let findBarDismissSpring = microSpring
    static let disclosureSpring = morphSpring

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
}

// MARK: - Fluid Blur-Scale-Opacity Transitions & Dual-Stage Elevation

/// Asymmetric blur + scale + opacity transition modifier (Radian-calibrated):
/// floating surfaces enter with crisp scale + 4 pt Gaussian bloom and spring bounce,
/// and exit faster with zero bounce and a gentle 5-6 pt blur-out.
private struct OrbitFluidPopModifier: ViewModifier {
    let scale: CGFloat
    let blur: CGFloat
    let opacity: Double
    let anchor: UnitPoint

    func body(content: Content) -> some View {
        content
            .scaleEffect(scale, anchor: anchor)
            .blur(radius: blur)
            .opacity(opacity)
    }
}

extension AnyTransition {
    static func orbitFluidPop(
        anchor: UnitPoint = .center, appearBlur: CGFloat = 4, dismissBlur: CGFloat = 5
    ) -> AnyTransition {
        func away(_ blur: CGFloat) -> AnyTransition {
            .modifier(
                active: OrbitFluidPopModifier(
                    scale: CGFloat(DesignMotion.entranceScale), blur: blur, opacity: 0, anchor: anchor),
                identity: OrbitFluidPopModifier(scale: 1, blur: 0, opacity: 1, anchor: anchor))
        }
        return .asymmetric(insertion: away(appearBlur), removal: away(dismissBlur))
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
