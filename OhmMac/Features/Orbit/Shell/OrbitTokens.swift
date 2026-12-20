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
    static let sidebarWidth: CGFloat = 236
    static let askDrawerWidth: CGFloat = 352
    static let inset: CGFloat = 16
    static let prose: CGFloat = 13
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
    /// Height of 2-column Favorites tiles in Sidebar mode.
    static let favoriteTileHeight: CGFloat = 32
    /// Continuous corner radius of Favorites tiles in Sidebar mode.
    static let favoriteTileRadius: CGFloat = 10
    /// Leading x-coordinate of the first traffic light button.
    static let trafficLightsLeadingX: CGFloat = 14
    /// Vertical center of the traffic lights inside the 40 pt header band.
    static let trafficLightsCenterY: CGFloat = 20
    /// Horizontal spacer width reserved for the three native traffic light buttons.
    static let trafficLightsSpacerWidth: CGFloat = 70
    /// Compact width range for left-aligned Topbar tabs.
    static let topbarTabMinWidth: CGFloat = 104
    static let topbarTabMaxWidth: CGFloat = 184
    /// Per-level horizontal indentation for nested Sidebar folders.
    static let folderIndent: CGFloat = 14

    // MARK: - Motion

    // Movement belongs to the window; controls answer a little faster.
    static let morphSpring = Animation.spring(duration: 0.22, bounce: 0)
    static let microSpring = Animation.spring(duration: 0.13, bounce: 0)
    static let sidebarOpenSpring = morphSpring
    static let sidebarCloseSpring = microSpring
    static let selectorSpring = microSpring
    static let floatAppearSpring = morphSpring
    static let floatDismissSpring = microSpring
    static let findBarAppearSpring = morphSpring
    static let findBarDismissSpring = microSpring
    static let disclosureSpring = morphSpring

    // MARK: - Atmospheric Glass Palette

    /// Subtle translucent tint composited over behind-window `.hudWindow` vibrancy
    /// so desktop wallpaper breathes warmly through the chrome.
    static func windowTint(for colorScheme: ColorScheme) -> Color {
        switch colorScheme {
        case .dark:
            Color(red: 0.05, green: 0.05, blue: 0.07).opacity(0.32)
        default:
            Color.clear
        }
    }

    /// Subtle 0.5 pt hairline rim around the frosted window and floating cards,
    /// legible over light and dark `.regularMaterial` alike.
    static func windowSpecularRim(for colorScheme: ColorScheme) -> Color {
        switch colorScheme {
        case .dark:
            Color.white.opacity(0.12)
        default:
            Color.black.opacity(0.09)
        }
    }

    /// Primary chrome text and active icon ink.
    static func primaryInk(for colorScheme: ColorScheme) -> Color {
        switch colorScheme {
        case .dark:
            Color.white.opacity(0.92)
        default:
            Color.black.opacity(0.88)
        }
    }

    /// Secondary chrome labels and resting icon ink.
    static func secondaryInk(for colorScheme: ColorScheme) -> Color {
        switch colorScheme {
        case .dark:
            Color.white.opacity(0.58)
        default:
            Color.black.opacity(0.54)
        }
    }

    /// Disabled / unavailable control opacity.
    static let inactiveControlOpacity: Double = 0.35

    /// Soft translucent fill for the currently active tab pill.
    static func activeTabFill(for colorScheme: ColorScheme) -> Color {
        switch colorScheme {
        case .dark:
            Color.white.opacity(0.14)
        default:
            Color.white.opacity(0.62)
        }
    }

    /// Subtle Liquid Glass top specular sheen on active tab pills.
    static func activeTabRim(for colorScheme: ColorScheme) -> Color {
        switch colorScheme {
        case .dark:
            Color.white.opacity(0.14)
        default:
            Color.white.opacity(0.65)
        }
    }

    /// Hover fill for icon buttons, idle tabs, and `+ New Tab`.
    static func hoverFill(for colorScheme: ColorScheme) -> Color {
        switch colorScheme {
        case .dark:
            Color.white.opacity(0.08)
        default:
            Color.black.opacity(0.06)
        }
    }

    static func spacePillFill(for colorScheme: ColorScheme, isHovered: Bool) -> Color {
        isHovered ? hoverFill(for: colorScheme) : .clear
    }

    static func favoriteTileFill(for colorScheme: ColorScheme, isActive: Bool, isHovered: Bool) -> Color {
        if isActive { return activeTabFill(for: colorScheme) }
        if isHovered { return hoverFill(for: colorScheme) }
        return colorScheme == .dark
            ? Color.white.opacity(0.07)
            : Color(nsColor: .controlBackgroundColor).opacity(0.78)
    }
    /// Ultra-fine 0.5 pt hairline divider for Sidebar sections, Space Picker, and split-tab rows.
    static func hairlineDivider(for colorScheme: ColorScheme) -> Color {
        switch colorScheme {
        case .dark:
            Color.white.opacity(0.10)
        default:
            Color.black.opacity(0.09)
        }
    }

    /// Subtle translucent veil for locked-space cards over behind-window vibrancy.
    static func emptyCanvasTint(for colorScheme: ColorScheme) -> Color {
        switch colorScheme {
        case .dark:
            Color.black.opacity(0.14)
        default:
            Color.white.opacity(0.08)
        }
    }

    /// Ambient shadow under each rounded WebView card.
    static func webCardShadow(for colorScheme: ColorScheme) -> Color {
        switch colorScheme {
        case .dark:
            Color.black.opacity(0.30)
        default:
            Color.black.opacity(0.10)
        }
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
        anchor: UnitPoint = .center,
        appearScale: CGFloat = 0.88,
        dismissScale: CGFloat = 0.84,
        appearBlur: CGFloat = 4,
        dismissBlur: CGFloat = 5
    ) -> AnyTransition {
        .asymmetric(
            insertion: .modifier(
                active: OrbitFluidPopModifier(scale: appearScale, blur: appearBlur, opacity: 0, anchor: anchor),
                identity: OrbitFluidPopModifier(scale: 1, blur: 0, opacity: 1, anchor: anchor)
            ),
            removal: .modifier(
                active: OrbitFluidPopModifier(scale: dismissScale, blur: dismissBlur, opacity: 0, anchor: anchor),
                identity: OrbitFluidPopModifier(scale: 1, blur: 0, opacity: 1, anchor: anchor)
            )
        )
    }
}

/// Two-stage elevation shadow pairing a wide ambient halo with a crisp contact shadow.
enum OrbitElevationProminence {
    case commandBar
    case popover
    case pill
}

extension View {
    func orbitElevatedShadow(colorScheme: ColorScheme, prominence: OrbitElevationProminence) -> some View {
        let isDark = (colorScheme == .dark)
        let (outerOpacity, outerRadius, outerY, innerOpacity, innerRadius, innerY):
            (Double, CGFloat, CGFloat, Double, CGFloat, CGFloat) =
                switch prominence {
                case .commandBar:
                    (isDark ? 0.52 : 0.22, 54, 20, isDark ? 0.40 : 0.14, 16, 6)
                case .popover:
                    (isDark ? 0.44 : 0.16, 34, 12, isDark ? 0.30 : 0.10, 10, 3)
                case .pill:
                    (isDark ? 0.36 : 0.12, 20, 7, isDark ? 0.24 : 0.08, 6, 2)
                }
        return
            self
            .shadow(color: Color.black.opacity(outerOpacity), radius: outerRadius, x: 0, y: outerY)
            .shadow(color: Color.black.opacity(innerOpacity), radius: innerRadius, x: 0, y: innerY)
    }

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
            keyCode: 53,
            modifiers: [],
            shouldHandle: shouldHandle,
            perform: perform
        )
    }

    /// Window-scoped key monitor that ignores IME composition, sheets, modals,
    /// non-key windows, and unrelated modifier combinations.
    func orbitKeyMonitor(
        isActive: Bool,
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        shouldHandle: @escaping @MainActor () -> Bool = { true },
        perform: @escaping @MainActor () -> Void
    ) -> some View {
        background {
            OrbitKeyMonitorRepresentable(
                isActive: isActive,
                keyCode: keyCode,
                modifiers: modifiers,
                shouldHandle: shouldHandle,
                perform: perform
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// Consistent subtle hairline rim around continuous rounded floating surfaces.
    func orbitHairlineRim(cornerRadius: CGFloat) -> some View {
        overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
    }
}

private struct OrbitKeyMonitorRepresentable: NSViewRepresentable {
    let isActive: Bool
    let keyCode: UInt16
    let modifiers: NSEvent.ModifierFlags
    let shouldHandle: @MainActor () -> Bool
    let perform: @MainActor () -> Void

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
        view.isActive = isActive
        view.keyCode = keyCode
        view.modifiers = modifiers
        view.shouldHandle = shouldHandle
        view.perform = perform
        view.syncMonitor()
    }

    @MainActor
    final class MonitorView: NSView {
        var isActive = false
        var keyCode: UInt16 = 53
        var modifiers: NSEvent.ModifierFlags = []
        var shouldHandle: () -> Bool = { true }
        var perform: () -> Void = {}
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            syncMonitor()
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { stop() }
            super.viewWillMove(toWindow: newWindow)
        }

        func syncMonitor() {
            guard window != nil, isActive else {
                stop()
                return
            }
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
                let eventKeyCode = event.keyCode
                let eventModifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                    .subtracting([.capsLock, .numericPad, .function])
                let windowNumber = event.windowNumber
                let handled = MainActor.assumeIsolated {
                    guard let self,
                        eventKeyCode == self.keyCode,
                        eventModifiers == self.modifiers
                    else { return false }
                    return self.handleKey(windowNumber: windowNumber)
                }
                return handled ? nil : event
            }
        }

        func stop() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        private func handleKey(windowNumber: Int) -> Bool {
            guard isActive,
                let win = window,
                win.windowNumber == windowNumber,
                win.isKeyWindow,
                win.attachedSheet == nil,
                NSApp.modalWindow == nil,
                (win.firstResponder as? NSTextInputClient)?.hasMarkedText() != true,
                shouldHandle()
            else { return false }
            perform()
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
