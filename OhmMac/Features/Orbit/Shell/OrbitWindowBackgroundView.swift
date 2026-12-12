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
                    material: .hudWindow,
                    blendingMode: .behindWindow,
                    state: .active
                )
                OrbitTokens.windowTint(for: colorScheme)
            }
        }
        .overlay {
            // Subtle 0.5 pt inner specular highlight along the rounded window perimeter.
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .inset(by: 0.5)
                .strokeBorder(OrbitTokens.windowSpecularRim(for: colorScheme), lineWidth: 0.5)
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
