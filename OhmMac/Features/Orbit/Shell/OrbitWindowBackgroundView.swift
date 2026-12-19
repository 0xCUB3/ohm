import AppKit
import SwiftUI

/// Full-bleed behind-window frosted desktop vibrancy sheet that forms Orbit's
/// entire browser chrome surface.
struct OrbitWindowBackgroundView: View {
    var spaceTint: Color? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Active Space's primary look color, or `nil` for private, locked, or missing Spaces.
    @MainActor
    static func spaceTint(for model: BrowserRootModel?) -> Color? {
        guard let model,
            !model.browser.isPrivateBrowsing,
            !model.selectedSpaceIsLocked,
            let space = model.browser.shownSpace
        else { return nil }
        let color = space.settings.look.primaryColor
        return Color(red: color.red, green: color.green, blue: color.blue)
    }

    var body: some View {
        let isDark = (colorScheme == .dark)
        ZStack {
            if reduceTransparency {
                (isDark
                    ? Color(red: 28 / 255, green: 28 / 255, blue: 32 / 255)
                    : Color(red: 244 / 255, green: 243 / 255, blue: 240 / 255))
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
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: spaceTint)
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

/// Thin interactive resize handle overlaid along a sidebar or drawer edge.
/// Double-clicking resets `width` to `defaultWidth`.
struct OrbitSidebarResizeHandle: View {
    @Binding var width: Double
    let range: ClosedRange<Double>
    let defaultWidth: Double
    var invertDelta: Bool = false

    @State private var dragStartWidth: Double?
    @State private var isHovering = false
    @State private var hasPushedCursor = false

    var body: some View {
        Color.clear
            .frame(width: 6)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { hovering in
                isHovering = hovering
                if hovering {
                    pushResizeCursor()
                } else if dragStartWidth == nil {
                    popResizeCursor()
                }
            }
            .onDisappear {
                dragStartWidth = nil
                isHovering = false
                popResizeCursor()
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let start = dragStartWidth ?? width
                        if dragStartWidth == nil {
                            dragStartWidth = start
                        }
                        let delta = invertDelta ? -Double(value.translation.width) : Double(value.translation.width)
                        let next = min(range.upperBound, max(range.lowerBound, start + delta))
                        if width != next {
                            width = next
                        }
                    }
                    .onEnded { _ in
                        dragStartWidth = nil
                        if !isHovering {
                            popResizeCursor()
                        }
                    }
            )
            .onTapGesture(count: 2) {
                width = defaultWidth
            }
    }

    private func pushResizeCursor() {
        guard !hasPushedCursor else { return }
        NSCursor.resizeLeftRight.push()
        hasPushedCursor = true
    }

    private func popResizeCursor() {
        guard hasPushedCursor else { return }
        NSCursor.pop()
        hasPushedCursor = false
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
