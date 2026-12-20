import AppKit
import SwiftUI

// MARK: - Shared Tactile Physics & Latched Detent State

/// Tactile physics shared by every vertical resize seam (sidebar, Ask drawer, split dividers).
enum OrbitResizePhysics {
    // MARK: - Static Variables

    static let hitWidth: CGFloat = 10
    static let hairlineWidth: CGFloat = 1
    static let hoverDwellDelay: Duration = .milliseconds(120)
    static let hairlineFadeDuration: TimeInterval = 0.15
    static let snapRadius: CGFloat = 8
    static let collapseArmDistance: CGFloat = 48
    static let rubberBandLimit: CGFloat = 56
    private static let rubberBandCoefficient: CGFloat = 0.55

    // MARK: - Actions

    /// Applies gentle rubber-band resistance beyond a limit.
    static func rubberBand(overshoot: CGFloat, limit: CGFloat = rubberBandLimit) -> CGFloat {
        guard overshoot != 0, limit > 0 else { return 0 }
        let sign: CGFloat = overshoot < 0 ? -1 : 1
        let distance = abs(overshoot)
        return sign * (1 - (1 / ((distance * rubberBandCoefficient / limit) + 1))) * limit
    }

    /// Evaluates a panel resize drag with rubber-band limits, magnetic default snap, and optional collapse arming.
    static func evaluatePanelWidth(
        start: CGFloat,
        translation: CGFloat,
        range: ClosedRange<CGFloat>,
        defaultWidth: CGFloat,
        collapseThreshold: CGFloat? = nil
    ) -> PanelEvaluation {
        let raw = start + translation
        let minW = range.lowerBound
        let maxW = range.upperBound

        if raw < minW {
            let visual = minW + rubberBand(overshoot: raw - minW)
            let armed = collapseThreshold.map { raw <= minW - $0 } ?? false
            return PanelEvaluation(
                visualWidth: max(0, visual),
                committedWidth: minW,
                zone: armed ? .collapseArmed : .minLimit,
                isCollapseArmed: armed,
                isAtMinLimit: true,
                isAtMaxLimit: false
            )
        }

        if raw > maxW {
            let visual = maxW + rubberBand(overshoot: raw - maxW)
            return PanelEvaluation(
                visualWidth: visual,
                committedWidth: maxW,
                zone: .maxLimit,
                isCollapseArmed: false,
                isAtMinLimit: false,
                isAtMaxLimit: true
            )
        }

        if range.contains(defaultWidth), abs(raw - defaultWidth) <= snapRadius {
            return PanelEvaluation(
                visualWidth: defaultWidth,
                committedWidth: defaultWidth,
                zone: .snapTarget,
                isCollapseArmed: false,
                isAtMinLimit: abs(defaultWidth - minW) < 0.5,
                isAtMaxLimit: abs(defaultWidth - maxW) < 0.5
            )
        }

        return PanelEvaluation(
            visualWidth: raw,
            committedWidth: raw,
            zone: .interior,
            isCollapseArmed: false,
            isAtMinLimit: abs(raw - minW) < 0.5,
            isAtMaxLimit: abs(raw - maxW) < 0.5
        )
    }

    // MARK: - Types

    struct PanelEvaluation: Equatable {
        let visualWidth: CGFloat
        let committedWidth: CGFloat
        let zone: OrbitResizeDetentState.Zone
        let isCollapseArmed: Bool
        let isAtMinLimit: Bool
        let isAtMaxLimit: Bool
    }
}

/// Latched haptic zone tracker so `OrbitHaptics.alignment()` fires once on entering a detent,
/// limit, or collapse-arm zone and re-arms only after leaving that zone.
struct OrbitResizeDetentState: Equatable {
    // MARK: - Types

    enum Zone: Equatable {
        case interior
        case snapTarget
        case minLimit
        case maxLimit
        case collapseArmed
    }

    // MARK: - Variables

    var zone: Zone = .interior

    // MARK: - Mutators

    mutating func transition(to next: Zone) -> Bool {
        guard next != zone else { return false }
        zone = next
        return next != .interior
    }
}

// MARK: - Shared Vertical Resize Seam

/// Single reusable vertical resize seam used by the sidebar edge, Ask drawer edge,
/// and split-pane dividers. Invisible at rest; reveals a quiet 1 pt hairline after
/// a 120 ms hover dwell (or immediately during drag) and shows directional resize cursors.
struct OrbitResizeSeam: View {
    // MARK: - Types

    private struct PanelConfig {
        let width: Binding<Double>
        let currentWidth: CGFloat
        let range: ClosedRange<Double>
        let defaultWidth: Double
        let invertDelta: Bool
        let liveWidth: Binding<Double?>?
        let collapseThreshold: CGFloat?
        let onCollapse: (() -> Void)?
    }

    private struct PanelDragState: Equatable {
        var startWidth: CGFloat
        var translation: CGFloat
        var zone: OrbitResizeDetentState.Zone
        var isAtMinLimit: Bool
        var isAtMaxLimit: Bool
    }

    // MARK: - Variables

    private let externalIsDragging: Bool
    private let externalIsAtMinLimit: Bool
    private let externalIsAtMaxLimit: Bool
    private let invertDirections: Bool
    private let accessibilityLabelText: String
    private let accessibilityValueText: String
    private let accessibilityIdentifierText: String?
    private let onAdjust: (CGFloat) -> Void
    private let onDoubleClick: () -> Void
    private let panelConfig: PanelConfig?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var panelDrag: PanelDragState?
    @State private var isHovered = false
    @State private var showsHoverHairline = false
    @State private var hoverDwellTask: Task<Void, Never>?

    private var isDragging: Bool {
        panelDrag != nil || externalIsDragging
    }

    private var isAtMinLimit: Bool {
        panelDrag?.isAtMinLimit ?? externalIsAtMinLimit
    }

    private var isAtMaxLimit: Bool {
        panelDrag?.isAtMaxLimit ?? externalIsAtMaxLimit
    }

    private var showsHairline: Bool {
        isDragging || showsHoverHairline
    }

    private var cursorDirections: NSHorizontalDirection.Set {
        let pinnedMin = isAtMinLimit && !isAtMaxLimit
        let pinnedMax = isAtMaxLimit && !isAtMinLimit
        if pinnedMin { return invertDirections ? .left : .right }
        if pinnedMax { return invertDirections ? .right : .left }
        return .all
    }

    private var panelHairlineColor: Color {
        if panelDrag?.zone == .collapseArmed {
            return OrbitTokens.primaryInk(for: colorScheme).opacity(0.42)
        }
        return OrbitTokens.hairlineDivider(for: colorScheme)
            .opacity(isDragging ? 1.0 : 0.85)
    }

    // MARK: - Initializers

    /// Custom-gesture initializer for callers that own their own `@GestureState` (such as split dividers).
    init(
        isDragging: Bool,
        isAtMinLimit: Bool,
        isAtMaxLimit: Bool,
        invertDirections: Bool = false,
        accessibilityLabel: String,
        accessibilityValue: String,
        accessibilityIdentifier: String? = nil,
        onAdjust: @escaping (CGFloat) -> Void,
        onDoubleClick: @escaping () -> Void
    ) {
        self.externalIsDragging = isDragging
        self.externalIsAtMinLimit = isAtMinLimit
        self.externalIsAtMaxLimit = isAtMaxLimit
        self.invertDirections = invertDirections
        self.accessibilityLabelText = accessibilityLabel
        self.accessibilityValueText = accessibilityValue
        self.accessibilityIdentifierText = accessibilityIdentifier
        self.onAdjust = onAdjust
        self.onDoubleClick = onDoubleClick
        self.panelConfig = nil
    }

    /// Panel-width initializer owning `@GestureState` drag tracking, rubber-band limits,
    /// magnetic default snap, optional drag-to-collapse, and animated double-click reset.
    init(
        width: Binding<Double>,
        currentWidth: CGFloat,
        range: ClosedRange<Double>,
        defaultWidth: Double,
        invertDelta: Bool = false,
        liveWidth: Binding<Double?>? = nil,
        collapseThreshold: CGFloat? = nil,
        onCollapse: (() -> Void)? = nil,
        accessibilityLabel: String = "Resize Sidebar",
        accessibilityIdentifier: String? = nil
    ) {
        let clamped = min(range.upperBound, max(range.lowerBound, Double(currentWidth)))
        self.externalIsDragging = false
        self.externalIsAtMinLimit = abs(clamped - range.lowerBound) < 0.5
        self.externalIsAtMaxLimit = abs(clamped - range.upperBound) < 0.5
        self.invertDirections = invertDelta
        self.accessibilityLabelText = accessibilityLabel
        self.accessibilityValueText = "\(Int(clamped.rounded())) points"
        self.accessibilityIdentifierText = accessibilityIdentifier
        self.onAdjust = { delta in
            let next = min(range.upperBound, max(range.lowerBound, width.wrappedValue + Double(delta)))
            if width.wrappedValue != next { width.wrappedValue = next }
        }
        self.onDoubleClick = {
            liveWidth?.wrappedValue = nil
            width.wrappedValue = defaultWidth
        }
        self.panelConfig = PanelConfig(
            width: width,
            currentWidth: currentWidth,
            range: range,
            defaultWidth: defaultWidth,
            invertDelta: invertDelta,
            liveWidth: liveWidth,
            collapseThreshold: collapseThreshold,
            onCollapse: onCollapse
        )
    }

    // MARK: - Body

    var body: some View {
        seamBody
            .onDisappear {
                cancelHoverDwell()
                isHovered = false
                showsHoverHairline = false
                panelConfig?.liveWidth?.wrappedValue = nil
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabelText)
            .accessibilityValue(panelAccessibilityValue)
            .modifier(OptionalAccessibilityIdentifier(identifier: accessibilityIdentifierText))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment:
                    onAdjust(panelConfig != nil ? 16 : 0.05)
                case .decrement:
                    onAdjust(panelConfig != nil ? -16 : -0.05)
                @unknown default:
                    break
                }
            }
    }

    @ViewBuilder
    private var seamBody: some View {
        if let config = panelConfig {
            seamContent.gesture(panelDragGesture(config: config))
        } else {
            seamContent
        }
    }

    private var seamContent: some View {
        ZStack {
            Color.clear
            Rectangle()
                .fill(panelHairlineColor)
                .frame(width: OrbitResizePhysics.hairlineWidth)
                .frame(maxHeight: .infinity)
                .opacity(showsHairline ? 1 : 0)
                .animation(
                    reduceMotion ? nil : .easeInOut(duration: OrbitResizePhysics.hairlineFadeDuration),
                    value: showsHairline
                )
                .allowsHitTesting(false)

            OrbitResizeCursorBridge(
                directions: cursorDirections,
                isActive: isHovered || isDragging,
                isDragging: isDragging
            )
            .allowsHitTesting(false)
        }
        .frame(width: OrbitResizePhysics.hitWidth)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { hovering in
            handleHoverChange(hovering)
        }
        .onChange(of: panelDrag) { _, drag in
            guard let config = panelConfig else { return }
            guard let drag else {
                config.liveWidth?.wrappedValue = nil
                return
            }
            let evaluation = evaluate(config: config, start: drag.startWidth, translation: drag.translation)
            config.liveWidth?.wrappedValue = Double(evaluation.visualWidth)
        }
        .onTapGesture(count: 2) {
            panelConfig?.liveWidth?.wrappedValue = nil
            withAnimation(reduceMotion ? nil : OrbitTokens.morphSpring) {
                onDoubleClick()
            }
        }
    }

    // MARK: - Actions

    private var panelAccessibilityValue: String {
        guard let config = panelConfig, let drag = panelDrag else { return accessibilityValueText }
        let evaluation = evaluate(config: config, start: drag.startWidth, translation: drag.translation)
        return "\(Int(evaluation.committedWidth.rounded())) points"
    }

    private func panelDragGesture(config: PanelConfig) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .updating($panelDrag) { value, state, _ in
                let start = state?.startWidth ?? config.currentWidth
                let rawDelta = config.invertDelta ? -value.translation.width : value.translation.width
                let evaluation = evaluate(config: config, start: start, translation: rawDelta)
                var detent = OrbitResizeDetentState(zone: state?.zone ?? .interior)
                if detent.transition(to: evaluation.zone) {
                    MainActor.assumeIsolated { OrbitHaptics.alignment() }
                }
                state = PanelDragState(
                    startWidth: start,
                    translation: rawDelta,
                    zone: detent.zone,
                    isAtMinLimit: evaluation.isAtMinLimit,
                    isAtMaxLimit: evaluation.isAtMaxLimit
                )
            }
            .onEnded { value in
                let rawDelta = config.invertDelta ? -value.translation.width : value.translation.width
                let evaluation = evaluate(config: config, start: config.currentWidth, translation: rawDelta)
                config.liveWidth?.wrappedValue = nil
                if evaluation.isCollapseArmed, let onCollapse = config.onCollapse {
                    withAnimation(reduceMotion ? nil : OrbitTokens.sidebarOpenSpring) {
                        onCollapse()
                    }
                    return
                }
                let committed = Double(evaluation.committedWidth)
                if config.width.wrappedValue != committed {
                    config.width.wrappedValue = committed
                }
            }
    }

    private func evaluate(
        config: PanelConfig,
        start: CGFloat,
        translation: CGFloat
    ) -> OrbitResizePhysics.PanelEvaluation {
        OrbitResizePhysics.evaluatePanelWidth(
            start: start,
            translation: translation,
            range: CGFloat(config.range.lowerBound)...CGFloat(config.range.upperBound),
            defaultWidth: CGFloat(config.defaultWidth),
            collapseThreshold: config.onCollapse != nil ? config.collapseThreshold : nil
        )
    }

    private func handleHoverChange(_ hovering: Bool) {
        isHovered = hovering
        if hovering {
            cancelHoverDwell()
            guard !isDragging else { return }
            hoverDwellTask = Task { @MainActor in
                try? await Task.sleep(for: OrbitResizePhysics.hoverDwellDelay)
                guard !Task.isCancelled, isHovered else { return }
                showsHoverHairline = true
            }
        } else {
            cancelHoverDwell()
            showsHoverHairline = false
        }
    }

    private func cancelHoverDwell() {
        hoverDwellTask?.cancel()
        hoverDwellTask = nil
    }
}

// MARK: - Compatibility Wrapper (until OrbitAskTabView migrates directly to OrbitResizeSeam)

/// Thin forwarding wrapper preserving compatibility for `OrbitAskTabView`.
// MARK: - Helpers

private struct OptionalAccessibilityIdentifier: ViewModifier {
    let identifier: String?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let identifier {
            content.accessibilityIdentifier(identifier)
        } else {
            content
        }
    }
}

private struct OrbitResizeCursorBridge: NSViewRepresentable {
    let directions: NSHorizontalDirection.Set
    let isActive: Bool
    let isDragging: Bool

    func makeNSView(context: Context) -> CursorHostView {
        CursorHostView()
    }

    func updateNSView(_ nsView: CursorHostView, context: Context) {
        nsView.update(directions: directions, isActive: isActive, isDragging: isDragging)
    }

    static func dismantleNSView(_ nsView: CursorHostView, coordinator: ()) {
        nsView.restoreIfNeeded()
    }

    @MainActor
    final class CursorHostView: NSView {
        private var directions: NSHorizontalDirection.Set = .all
        private var isActive = false
        private var isDragging = false
        private var didSetCursor = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func resetCursorRects() {
            super.resetCursorRects()
            guard isActive else { return }
            addCursorRect(bounds, cursor: .columnResize(directions: directions))
        }

        func update(directions: NSHorizontalDirection.Set, isActive: Bool, isDragging: Bool) {
            let directionsChanged = self.directions != directions
            let activeChanged = self.isActive != isActive
            self.directions = directions
            self.isActive = isActive
            self.isDragging = isDragging

            if directionsChanged || activeChanged {
                window?.invalidateCursorRects(for: self)
            }

            if isActive {
                if isDragging || directionsChanged || !didSetCursor {
                    NSCursor.columnResize(directions: directions).set()
                    didSetCursor = true
                }
            } else {
                restoreIfNeeded()
            }
        }

        func restoreIfNeeded() {
            guard didSetCursor else { return }
            didSetCursor = false
            NSCursor.arrow.set()
        }
    }
}
