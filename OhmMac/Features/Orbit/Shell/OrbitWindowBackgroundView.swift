import AppKit
import SwiftUI

// MARK: - Space Atmosphere Helpers

extension SpaceModel {
    /// Primary look color of this Space, ready for subtle atmospheric washes.
    var atmosphereTint: Color {
        let color = settings.look.primaryColor
        return Color(red: color.red, green: color.green, blue: color.blue)
    }
}

extension BrowserRootModel {
    /// Active Space's atmospheric tint, or `nil` for private, locked, or missing Spaces.
    var activeSpaceTint: Color? {
        guard !browser.isPrivateBrowsing,
            !selectedSpaceIsLocked,
            let space = browser.shownSpace
        else { return nil }
        return space.atmosphereTint
    }
}

/// Shared atmospheric backdrop for Orbit windows, blank start canvases, and Ask home surfaces.
/// Respects both `accessibilityReduceTransparency` and `accessibilityReduceMotion`.
struct OrbitSpaceAtmosphere: View {
    enum Style {
        /// Full-bleed behind-window vibrancy with a diagonal Space wash.
        case window
        /// Elevated card canvas with a soft radial Space wash from the top edge.
        case canvas
    }

    var style: Style
    var spaceTint: Color? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isDark = (colorScheme == .dark)
        ZStack {
            switch style {
            case .window:
                if reduceTransparency {
                    Color(nsColor: .windowBackgroundColor)
                } else {
                    OrbitVisualEffectRepresentable(
                        material: .sidebar,
                        blendingMode: .behindWindow,
                        state: .followsWindowActiveState
                    )
                    OrbitTokens.windowTint(for: colorScheme)
                    if let spaceTint {
                        LinearGradient(
                            colors: [
                                spaceTint.opacity(isDark ? 0.14 : 0.11),
                                spaceTint.opacity(isDark ? 0.06 : 0.05),
                                .clear,
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    }
                }
            case .canvas:
                Color(nsColor: .windowBackgroundColor)
                    .opacity(reduceTransparency ? 1 : (isDark ? 0.72 : 0.86))
                if !reduceTransparency {
                    let washColor =
                        spaceTint?.opacity(isDark ? 0.11 : 0.08)
                        ?? Color(nsColor: .separatorColor).opacity(0.14)
                    RadialGradient(
                        colors: [washColor, .clear],
                        center: .top,
                        startRadius: 20,
                        endRadius: 520
                    )
                }
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: spaceTint)
    }
}

/// Full-bleed behind-window frosted desktop vibrancy sheet that forms Orbit's
/// entire browser chrome surface.
struct OrbitWindowBackgroundView: View {
    var spaceTint: Color? = nil

    var body: some View {
        OrbitSpaceAtmosphere(style: .window, spaceTint: spaceTint)
            .overlay {
                // Subtle 0.5 pt hairline rim, concentric with the rounded window perimeter.
                RoundedRectangle(cornerRadius: OrbitTokens.windowCornerRadius - 0.5, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 0.5)
                    .padding(0.5)
                    .allowsHitTesting(false)
            }
            .ignoresSafeArea()
    }
}

/// Reusable `NSVisualEffectView` wrapper supporting behind-window and within-window frosted materials.
struct OrbitVisualEffectRepresentable: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var blendingMode: NSVisualEffectView.BlendingMode
    var state: NSVisualEffectView.State = .active
    var isEmphasized: Bool = true

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        view.isEmphasized = isEmphasized
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        if view.material != material { view.material = material }
        if view.blendingMode != blendingMode { view.blendingMode = blendingMode }
        if view.state != state { view.state = state }
        if view.isEmphasized != isEmphasized { view.isEmphasized = isEmphasized }
    }
}

/// Native AppKit window-drag handle placed behind empty Topbar / Sidebar header
/// space so dragging moves the borderless window smoothly while double-clicking
/// zooms according to macOS System Settings.
struct OrbitWindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> OrbitWindowDragHostView {
        OrbitWindowDragHostView()
    }

    func updateNSView(_ nsView: OrbitWindowDragHostView, context: Context) {}
}

@MainActor
final class OrbitWindowDragHostView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let window else {
            super.mouseDown(with: event)
            return
        }
        if event.clickCount == 2 {
            let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
            switch action {
            case "Minimize":
                window.miniaturize(nil)
            case "None":
                break
            default:
                window.zoom(nil)
            }
            return
        }
        window.performDrag(with: event)
    }
}

extension View {
    /// Applies native macOS 26+ Liquid Glass (`.glassEffect`) to any floating Orbit control,
    /// pill, card, or overlay, falling back to AppKit `.popover` vibrancy on macOS 15.
    @ViewBuilder
    func orbitGlassSurface<S: Shape>(
        in shape: S,
        interactive: Bool = false
    ) -> some View {
        if #available(macOS 26.0, *) {
            if interactive {
                self.glassEffect(.regular.interactive(), in: shape)
            } else {
                self.glassEffect(.regular, in: shape)
            }
        } else {
            self
                .background {
                    OrbitVisualEffectRepresentable(material: .popover, blendingMode: .withinWindow)
                        .clipShape(shape)
                }
        }
    }

    /// Unified floating glass surface combining macOS 26+ Liquid Glass (without a duplicate
    /// stroke rim) or macOS 15 popover vibrancy + single hairline rim, plus scheme-aware elevation.
    func orbitFloatingSurface<S: InsettableShape>(
        in shape: S,
        prominence: OrbitElevationProminence? = .popover,
        interactive: Bool = false
    ) -> some View {
        modifier(
            OrbitFloatingSurfaceModifier(
                shape: shape,
                prominence: prominence,
                interactive: interactive
            )
        )
    }

    /// Shared native popover chrome using the window background surface.
    func orbitPopoverSurface(colorScheme _: ColorScheme = .light) -> some View {
        presentationBackground(Color(nsColor: .windowBackgroundColor))
    }

    /// Unified floating glass card surface (retained for callers outside Shell/):
    /// keeps text legible over bright web pages and delegates to `orbitFloatingSurface`
    /// so macOS 26 avoids duplicate stroke rims.
    func orbitFloatCard(
        cornerRadius: CGFloat = OrbitTokens.floatCornerRadius,
        colorScheme: ColorScheme,
        elevated: Bool = true
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let backingOpacity: Double = colorScheme == .dark ? 0.36 : 0.62
        return
            self
            .background(Color(nsColor: .windowBackgroundColor).opacity(backingOpacity), in: shape)
            .clipShape(shape)
            .orbitFloatingSurface(in: shape, prominence: elevated ? .popover : nil)
    }
}

private struct OrbitFloatingSurfaceModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let prominence: OrbitElevationProminence?
    let interactive: Bool

    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let base = content.orbitGlassSurface(in: shape, interactive: interactive)
        if #available(macOS 26.0, *) {
            if let prominence {
                applyShadow(to: base, prominence: prominence)
            } else {
                base
            }
        } else {
            let rimmed = base.orbitHairlineRim(in: shape)
            if let prominence {
                applyShadow(to: rimmed, prominence: prominence)
            } else {
                rimmed
            }
        }
    }

    private func applyShadow<V: View>(to view: V, prominence: OrbitElevationProminence) -> some View {
        let isDark = (colorScheme == .dark)
        let (outerOpacity, outerRadius, outerY, innerOpacity, innerRadius, innerY):
            (Double, CGFloat, CGFloat, Double, CGFloat, CGFloat) =
                switch prominence {
                case .commandBar:
                    (isDark ? 0.34 : 0.14, 42, 16, isDark ? 0.22 : 0.08, 14, 5)
                case .popover:
                    (isDark ? 0.28 : 0.12, 28, 10, isDark ? 0.18 : 0.06, 9, 3)
                case .pill:
                    (isDark ? 0.22 : 0.10, 16, 6, isDark ? 0.14 : 0.05, 5, 2)
                }
        return
            view
            .shadow(color: .black.opacity(outerOpacity), radius: outerRadius, x: 0, y: outerY)
            .shadow(color: .black.opacity(innerOpacity), radius: innerRadius, x: 0, y: innerY)
    }
}
