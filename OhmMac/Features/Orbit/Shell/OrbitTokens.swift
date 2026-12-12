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
    /// Exact Sidebar width when expanded.
    static let sidebarWidth: CGFloat = 260
    /// Companion Ask Drawer width (`⌘E` or clicking an agent dot).
    static let askDrawerWidth: CGFloat = 380
    /// Uniform height for Topbar & Sidebar controls and tab pills.
    static let controlHeight: CGFloat = 30
    /// Continuous corner radius for active/hovered tab pills.
    static let tabCornerRadius: CGFloat = 8
    /// Continuous corner radius for compact icon buttons and Space Picker pill.
    static let controlCornerRadius: CGFloat = 6
    /// Continuous concentric corner radius for WebView cards (`outerRadius - 5 pt`).
    static let webViewCornerRadius: CGFloat = 10.5
    /// Continuous corner radius for the floating Peek card.
    static let peekCornerRadius: CGFloat = 12
    /// Height of 2-column Favorites tiles in Sidebar mode.
    static let favoriteTileHeight: CGFloat = 42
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
    static let topbarTabMaxWidth: CGFloat = 152
    /// Per-level horizontal indentation for nested Sidebar folders.
    static let folderIndent: CGFloat = 14

    // MARK: - Motion

    /// Crisp critically-damped Sidebar open spring (160 ms, zero wobble).
    static let sidebarOpenSpring = Animation.spring(duration: 0.16, bounce: 0.0)
    /// Slightly faster, overdamped Sidebar close spring (140 ms, zero overshoot).
    static let sidebarCloseSpring = Animation.spring(duration: 0.14, bounce: -0.10)
    /// Legacy alias kept for symmetric callers.
    static let morphSpring = sidebarOpenSpring
    /// Razor-sharp overdamped selector/hover indicator spring (80 ms).
    static let selectorSpring = Animation.spring(duration: 0.08, bounce: -0.10)
    /// Floating surface entrance spring (280 ms, subtle controlled bounce).
    static let floatAppearSpring = Animation.spring(duration: 0.28, bounce: 0.18)
    /// Floating surface dismissal spring (180 ms, faster with zero bounce).
    static let floatDismissSpring = Animation.spring(duration: 0.18, bounce: 0.0)
    /// Exact top-right Find pill appear/dismiss springs (asymmetric enter vs exit).
    static let findBarAppearSpring = Animation.spring(duration: 0.30, bounce: 0.20)
    static let findBarDismissSpring = Animation.spring(duration: 0.20, bounce: 0.0)
    /// Smooth container width/card expansion spring (320 ms, light bounce).
    static let morphWidthSpring = Animation.spring(duration: 0.32, bounce: 0.14)
    /// Crisp tactile spring for hover, press, and pill reveals.
    static let microSpring = Animation.spring(duration: 0.14, bounce: 0.0)
    /// Subtle disclosure motion for collapsible folders and popovers.
    static let disclosureSpring = Animation.spring(duration: 0.22, bounce: 0.0)

    // MARK: - Atmospheric Glass Palette

    /// Subtle translucent tint composited over behind-window `.hudWindow` vibrancy
    /// so desktop wallpaper breathes warmly through the chrome.
    static func windowTint(for colorScheme: ColorScheme) -> Color {
        switch colorScheme {
        case .dark:
            Color(red: 0.05, green: 0.05, blue: 0.07).opacity(0.56)
        default:
            Color.white.opacity(0.10)
        }
    }

    /// Subtle 0.5 pt inner specular rim around the frosted window contour.
    static func windowSpecularRim(for colorScheme: ColorScheme) -> Color {
        switch colorScheme {
        case .dark:
            Color.white.opacity(0.20)
        default:
            Color.white.opacity(0.45)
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

    /// Resting translucent fill for the Space Picker pill (`Space Name ⌄`).
    static func spacePillFill(for colorScheme: ColorScheme, isHovered: Bool) -> Color {
        switch colorScheme {
        case .dark:
            Color.white.opacity(isHovered ? 0.14 : 0.09)
        default:
            Color.black.opacity(isHovered ? 0.10 : 0.065)
        }
    }

    /// Frosted tile fill for Favorites grid (Sidebar) and compact Favorites pills (Topbar).
    static func favoriteTileFill(for colorScheme: ColorScheme, isActive: Bool, isHovered: Bool) -> Color {
        switch colorScheme {
        case .dark:
            if isActive { return Color.white.opacity(0.17) }
            return Color.white.opacity(isHovered ? 0.12 : 0.08)
        default:
            if isActive { return Color.white.opacity(0.68) }
            return Color.black.opacity(isHovered ? 0.08 : 0.05)
        }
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
        switch prominence {
        case .commandBar:
            return AnyView(
                self
                    .shadow(color: Color.black.opacity(isDark ? 0.52 : 0.22), radius: 54, x: 0, y: 20)
                    .shadow(color: Color.black.opacity(isDark ? 0.40 : 0.14), radius: 16, x: 0, y: 6)
            )
        case .popover:
            return AnyView(
                self
                    .shadow(color: Color.black.opacity(isDark ? 0.44 : 0.16), radius: 34, x: 0, y: 12)
                    .shadow(color: Color.black.opacity(isDark ? 0.30 : 0.10), radius: 10, x: 0, y: 3)
            )
        case .pill:
            return AnyView(
                self
                    .shadow(color: Color.black.opacity(isDark ? 0.36 : 0.12), radius: 20, x: 0, y: 7)
                    .shadow(color: Color.black.opacity(isDark ? 0.24 : 0.08), radius: 6, x: 0, y: 2)
            )
        }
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
