import AppKit
import SwiftUI

/// Full-bleed behind-window frosted desktop vibrancy sheet that forms Orbit's
/// entire browser chrome surface.
struct OrbitWindowBackgroundView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            if reduceTransparency {
                (colorScheme == .dark
                    ? Color(red: 28 / 255, green: 28 / 255, blue: 32 / 255)
                    : Color(red: 244 / 255, green: 243 / 255, blue: 240 / 255))
            } else {
                OrbitVisualEffectRepresentable(
                    material: .sidebar,
                    blendingMode: .behindWindow,
                    state: .followsWindowActiveState
                )
                OrbitTokens.windowTint(for: colorScheme)
            }
        }
        .overlay {
            // Subtle 0.5 pt hairline rim, concentric with the rounded window perimeter.
            RoundedRectangle(cornerRadius: OrbitTokens.windowCornerRadius - 0.5, style: .continuous)
                .strokeBorder(OrbitTokens.windowSpecularRim(for: colorScheme), lineWidth: 0.5)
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

    /// Unified floating glass card surface (Command Palette, Agents popover, Approval card, Source picker):
    /// one tint, one specular rim, one radius, and optional popover shadow.
    func orbitFloatCard(
        cornerRadius: CGFloat = OrbitTokens.floatCornerRadius,
        colorScheme: ColorScheme,
        elevated: Bool = true
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return
            self
            .background {
                shape
                    .fill(Color(nsColor: .windowBackgroundColor).opacity(colorScheme == .dark ? 0.58 : 0.82))
                    .orbitGlassSurface(in: shape)
            }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(OrbitTokens.windowSpecularRim(for: colorScheme), lineWidth: 0.5)
            }
            .shadow(
                color: elevated ? Color.black.opacity(colorScheme == .dark ? 0.42 : 0.14) : .clear,
                radius: elevated ? 20 : 0,
                x: 0,
                y: elevated ? 8 : 0
            )
    }
}
