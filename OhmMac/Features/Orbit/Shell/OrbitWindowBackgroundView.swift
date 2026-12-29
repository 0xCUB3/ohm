import AppKit
import SwiftUI

struct OrbitVisualEffectRepresentable: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var blendingMode: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        // What shows the desktop dims with the window, as the sidebar beside it does.
        view.state = blendingMode == .behindWindow ? .followsWindowActiveState : .active
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        if view.material != material { view.material = material }
        if view.blendingMode != blendingMode { view.blendingMode = blendingMode }
    }
}

/// What is behind the window, softly, under a wash of the page's own ground that keeps words readable over anything.
/// The sidebars, the frame around the page and a light Start Page all lie on it, so nothing shows where one ends.
struct OrbitWindowGround: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        OrbitVisualEffectRepresentable(material: .underWindowBackground, blendingMode: .behindWindow)
            .overlay { BrowserStartPageCard.ground.opacity(colorScheme == .dark ? 0.8 : 0.5) }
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

    /// The shadow of a floating surface alone, for one that brings its own ground.
    func orbitElevation(_ prominence: OrbitElevationProminence?) -> some View {
        modifier(OrbitElevationModifier(prominence: prominence))
    }

    func ohmPopover<Content: View>(
        isPresented: Binding<Bool>, arrowEdge: Edge, @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        popover(isPresented: isPresented, arrowEdge: arrowEdge) {
            OrbitMacPopoverSurface(content: content)
        }
    }
}

private struct OrbitMacPopoverSurface<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .presentationBackground(OrbitGround.raised(for: colorScheme))
    }
}

private struct OrbitFloatingSurfaceModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let prominence: OrbitElevationProminence?
    let interactive: Bool

    func body(content: Content) -> some View {
        let base = content.orbitGlassSurface(in: shape, interactive: interactive)
        if #available(macOS 26.0, *) {
            base.orbitElevation(prominence)
        } else {
            base.orbitHairlineRim(in: shape).orbitElevation(prominence)
        }
    }
}

private struct OrbitElevationModifier: ViewModifier {
    let prominence: OrbitElevationProminence?

    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if let prominence {
            shadowed(content, prominence: prominence)
        } else {
            content
        }
    }

    private func shadowed(_ view: Content, prominence: OrbitElevationProminence) -> some View {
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
