import SwiftUI

// MARK: - Shared Tactile Physics

/// Tactile physics shared by every vertical resize seam (sidebar, Ask drawer, split dividers).
enum OrbitResizePhysics {
    // MARK: - Static Variables

    static let hitWidth: CGFloat = 10
    static let hairlineWidth: CGFloat = 1
    static let hoverDwellSeconds: TimeInterval = 0.12
    static let hairlineFadeDuration: TimeInterval = 0.15
    static let snapRadius: CGFloat = 8
    static let rubberBandLimit: CGFloat = 56
    private static let rubberBandCoefficient: CGFloat = 0.55

    // MARK: - Actions

    /// Applies gentle rubber-band resistance beyond a limit.
    static func rubberBand(overshoot: CGFloat, limit: CGFloat = rubberBandLimit) -> CGFloat {
        guard overshoot != 0, limit > 0 else { return 0 }
        let sign: CGFloat = overshoot < 0 ? -1 : 1
        return sign * (1 - (1 / ((abs(overshoot) * rubberBandCoefficient / limit) + 1))) * limit
    }

    /// Evaluates a resize drag with rubber-band limits and a magnetic default snap.
    static func evaluatePanelWidth(
        start: CGFloat,
        translation: CGFloat,
        range: ClosedRange<CGFloat>,
        defaultWidth: CGFloat,
        rubberBandLimit: CGFloat = rubberBandLimit
    ) -> PanelEvaluation {
        let raw = start + translation
        let minW = range.lowerBound
        let maxW = range.upperBound

        let visualWidth: CGFloat
        let committedWidth: CGFloat
        let zone: Zone

        if raw < minW {
            visualWidth = max(0, minW + rubberBand(overshoot: raw - minW, limit: rubberBandLimit))
            committedWidth = minW
            zone = .minLimit
        } else if raw > maxW {
            visualWidth = maxW + rubberBand(overshoot: raw - maxW, limit: rubberBandLimit)
            committedWidth = maxW
            zone = .maxLimit
        } else if range.contains(defaultWidth), abs(raw - defaultWidth) <= snapRadius {
            visualWidth = defaultWidth
            committedWidth = defaultWidth
            zone = .snapTarget
        } else {
            visualWidth = raw
            committedWidth = raw
            zone = .interior
        }

        return PanelEvaluation(
            visualWidth: visualWidth,
            committedWidth: committedWidth,
            zone: zone,
            isAtMinLimit: abs(committedWidth - minW) < 0.5,
            isAtMaxLimit: abs(committedWidth - maxW) < 0.5
        )
    }

    // MARK: - Types

    enum Zone: Equatable {
        case interior, snapTarget, minLimit, maxLimit
    }

    struct PanelEvaluation: Equatable {
        let visualWidth: CGFloat
        let committedWidth: CGFloat
        let zone: Zone
        let isAtMinLimit: Bool
        let isAtMaxLimit: Bool
    }
}

// MARK: - Shared Vertical Resize Seam

/// Single reusable vertical resize seam used by the sidebar edge, Ask drawer edge,
/// and split-pane dividers. Invisible at rest; reveals a quiet 1 pt hairline after
/// a 120 ms hover dwell (or immediately during drag) and shows directional resize cursors.
struct OrbitResizeSeam: View {
    // MARK: - Types

    struct DragEvaluation: Equatable {
        let panel: OrbitResizePhysics.PanelEvaluation
        let accessibilityValue: String
    }

    private struct DragState: Equatable {
        var anchor: CGFloat
        var translation: CGFloat
        var pixelVisualWidth: CGFloat
        var evaluation: DragEvaluation
    }

    // MARK: - Variables

    private let minimumDistance: CGFloat
    private let accessibilityLabelText: String
    private let accessibilityIdentifierText: String?
    private let restingEvaluation: DragEvaluation
    private let currentAnchor: () -> CGFloat
    private let evaluateDrag: (_ anchor: CGFloat, _ translation: CGFloat) -> DragEvaluation
    private let onDragChanged: (_ anchor: CGFloat, _ translation: CGFloat, _ evaluation: DragEvaluation) -> Void
    private let onDragEnded:
        (
            _ anchor: CGFloat, _ translation: CGFloat, _ evaluation: DragEvaluation, _ reduceMotion: Bool
        ) -> Void
    private let onDragCancelled: (_ reduceMotion: Bool) -> Void
    private let onAdjust: (CGFloat) -> Void
    private let adjustStep: CGFloat
    private let onDoubleClick: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @GestureState private var dragState: DragState?
    @State private var isHovered = false

    private var isDragging: Bool { dragState != nil }
    private var evaluation: DragEvaluation { dragState?.evaluation ?? restingEvaluation }
    private var showsHairline: Bool { isDragging || isHovered }

    private var cursorDirections: HorizontalDirection.Set {
        let panel = evaluation.panel
        if panel.isAtMinLimit && !panel.isAtMaxLimit { return .trailing }
        if panel.isAtMaxLimit && !panel.isAtMinLimit { return .leading }
        return .all
    }

    private var hairlineColor: Color {
        Color(nsColor: .separatorColor).opacity(isDragging ? 1.0 : 0.85)
    }

    // MARK: - Initializers

    /// Unified closure-based initializer for any vertical seam (sidebars, drawers, split dividers).
    init(
        restingEvaluation: DragEvaluation,
        minimumDistance: CGFloat = 1,
        adjustStep: CGFloat = 0.05,
        accessibilityLabel: String,
        accessibilityIdentifier: String? = nil,
        anchor: @escaping () -> CGFloat = { 0 },
        evaluate: @escaping (_ anchor: CGFloat, _ translation: CGFloat) -> DragEvaluation,
        onDragChanged: @escaping (_ anchor: CGFloat, _ translation: CGFloat) -> Void,
        onDragEnded:
            @escaping (
                _ anchor: CGFloat, _ translation: CGFloat, _ evaluation: DragEvaluation, _ reduceMotion: Bool
            ) -> Void,
        onDragCancelled: @escaping (_ reduceMotion: Bool) -> Void = { _ in },
        onAdjust: @escaping (CGFloat) -> Void,
        onDoubleClick: @escaping () -> Void
    ) {
        self.init(
            restingEvaluation: restingEvaluation,
            minimumDistance: minimumDistance,
            adjustStep: adjustStep,
            accessibilityLabel: accessibilityLabel,
            accessibilityIdentifier: accessibilityIdentifier,
            anchor: anchor,
            evaluate: evaluate,
            onDragChanged: { anchor, translation, _ in onDragChanged(anchor, translation) },
            onDragEnded: onDragEnded,
            onDragCancelled: onDragCancelled,
            onAdjust: onAdjust,
            onDoubleClick: onDoubleClick
        )
    }

    /// Initializer that forwards the already-evaluated drag result to `onDragChanged` to avoid double evaluation.
    init(
        restingEvaluation: DragEvaluation,
        minimumDistance: CGFloat = 1,
        adjustStep: CGFloat = 0.05,
        accessibilityLabel: String,
        accessibilityIdentifier: String? = nil,
        anchor: @escaping () -> CGFloat = { 0 },
        evaluate: @escaping (_ anchor: CGFloat, _ translation: CGFloat) -> DragEvaluation,
        onDragChanged: @escaping (_ anchor: CGFloat, _ translation: CGFloat, _ evaluation: DragEvaluation) -> Void,
        onDragEnded:
            @escaping (
                _ anchor: CGFloat, _ translation: CGFloat, _ evaluation: DragEvaluation, _ reduceMotion: Bool
            ) -> Void,
        onDragCancelled: @escaping (_ reduceMotion: Bool) -> Void = { _ in },
        onAdjust: @escaping (CGFloat) -> Void,
        onDoubleClick: @escaping () -> Void
    ) {
        self.restingEvaluation = restingEvaluation
        self.minimumDistance = minimumDistance
        self.adjustStep = adjustStep
        self.accessibilityLabelText = accessibilityLabel
        self.accessibilityIdentifierText = accessibilityIdentifier
        self.currentAnchor = anchor
        self.evaluateDrag = evaluate
        self.onDragChanged = onDragChanged
        self.onDragEnded = onDragEnded
        self.onDragCancelled = onDragCancelled
        self.onAdjust = onAdjust
        self.onDoubleClick = onDoubleClick
    }

    /// Panel-width convenience initializer owning rubber-band limits, magnetic default snap,
    /// and animated double-click reset.
    ///
    /// - Parameter currentWidth: Must be the resting/stored width, excluding any live drag override.
    init(
        width: Binding<Double>,
        currentWidth: CGFloat,
        range: ClosedRange<Double>,
        defaultWidth: Double,
        liveWidth: Binding<Double?>,
        accessibilityLabel: String,
        accessibilityIdentifier: String
    ) {
        let clamped = min(range.upperBound, max(range.lowerBound, Double(currentWidth)))
        let cgRange = CGFloat(range.lowerBound)...CGFloat(range.upperBound)
        let evalPanel: (CGFloat, CGFloat) -> OrbitResizePhysics.PanelEvaluation = { start, translation in
            OrbitResizePhysics.evaluatePanelWidth(
                start: start,
                translation: translation,
                range: cgRange,
                defaultWidth: CGFloat(defaultWidth)
            )
        }
        let makeEvaluation: (OrbitResizePhysics.PanelEvaluation) -> DragEvaluation = { panel in
            DragEvaluation(panel: panel, accessibilityValue: "\(Int(panel.committedWidth.rounded())) points")
        }

        self.init(
            restingEvaluation: makeEvaluation(evalPanel(CGFloat(clamped), 0)),
            minimumDistance: 1,
            adjustStep: 16,
            accessibilityLabel: accessibilityLabel,
            accessibilityIdentifier: accessibilityIdentifier,
            anchor: { currentWidth },
            evaluate: { anchor, translation in
                makeEvaluation(evalPanel(anchor, translation))
            },
            onDragChanged: { _, _, evaluation in
                let next = Double(evaluation.panel.visualWidth)
                if liveWidth.wrappedValue != next { liveWidth.wrappedValue = next }
            },
            onDragEnded: { _, _, evaluation, reduceMotion in
                let panel = evaluation.panel
                let committed = Double(panel.committedWidth)
                let commit = {
                    liveWidth.wrappedValue = nil
                    if width.wrappedValue != committed { width.wrappedValue = committed }
                }
                if panel.zone == .minLimit || panel.zone == .maxLimit {
                    withAnimation(reduceMotion ? nil : OrbitTokens.morphSpring, commit)
                } else {
                    commit()
                }
            },
            onDragCancelled: { reduceMotion in
                if liveWidth.wrappedValue != nil {
                    withAnimation(reduceMotion ? nil : OrbitTokens.morphSpring) {
                        liveWidth.wrappedValue = nil
                    }
                }
            },
            onAdjust: { delta in
                let next = min(range.upperBound, max(range.lowerBound, width.wrappedValue + Double(delta)))
                if width.wrappedValue != next { width.wrappedValue = next }
            },
            onDoubleClick: {
                liveWidth.wrappedValue = nil
                width.wrappedValue = defaultWidth
            }
        )
    }

    // MARK: - Body

    var body: some View {
        ZStack {
            Color.clear
            Rectangle()
                .fill(hairlineColor)
                .frame(width: OrbitResizePhysics.hairlineWidth)
                .frame(maxHeight: .infinity)
                .opacity(showsHairline ? 1 : 0)
                .animation(
                    reduceMotion
                        ? nil
                        : .easeInOut(duration: OrbitResizePhysics.hairlineFadeDuration)
                            .delay(isHovered && !isDragging ? OrbitResizePhysics.hoverDwellSeconds : 0),
                    value: showsHairline
                )
                .allowsHitTesting(false)
        }
        .frame(width: OrbitResizePhysics.hitWidth)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .pointerStyle(.columnResize(directions: cursorDirections))
        .onHover { isHovered = $0 }
        .gesture(seamDragGesture)
        .onChange(of: dragState) { _, state in
            if let state {
                onDragChanged(state.anchor, state.translation, state.evaluation)
            } else {
                onDragCancelled(reduceMotion)
            }
        }
        .onTapGesture(count: 2) {
            withAnimation(reduceMotion ? nil : OrbitTokens.morphSpring) {
                onDoubleClick()
            }
        }
        .onDisappear {
            isHovered = false
            onDragCancelled(reduceMotion)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabelText)
        .accessibilityValue(evaluation.accessibilityValue)
        .accessibilityIdentifier(accessibilityIdentifierText ?? "")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onAdjust(adjustStep)
            case .decrement: onAdjust(-adjustStep)
            @unknown default: break
            }
        }
    }

    // MARK: - Actions

    private var seamDragGesture: some Gesture {
        DragGesture(minimumDistance: minimumDistance, coordinateSpace: .global)
            .updating($dragState) { value, state, _ in
                let captured = state?.anchor ?? currentAnchor()
                let rawDelta = value.translation.width
                let previousZone = state?.evaluation.panel.zone ?? restingEvaluation.panel.zone
                let evaluation = evaluateDrag(captured, rawDelta)
                let scale = max(1, displayScale)
                let pixelVisualWidth = (evaluation.panel.visualWidth * scale).rounded() / scale
                if evaluation.panel.zone != previousZone && evaluation.panel.zone != .interior {
                    MainActor.assumeIsolated { OrbitHaptics.alignment() }
                }
                if let existing = state,
                    existing.pixelVisualWidth == pixelVisualWidth,
                    existing.evaluation.panel.zone == evaluation.panel.zone,
                    existing.evaluation.panel.isAtMinLimit == evaluation.panel.isAtMinLimit,
                    existing.evaluation.panel.isAtMaxLimit == evaluation.panel.isAtMaxLimit
                {
                    return
                }
                state = DragState(
                    anchor: captured, translation: rawDelta, pixelVisualWidth: pixelVisualWidth,
                    evaluation: evaluation)
            }
            .onEnded { value in
                let captured = dragState?.anchor ?? currentAnchor()
                let rawDelta = value.translation.width
                let evaluation: DragEvaluation
                if let existing = dragState, existing.anchor == captured, existing.translation == rawDelta {
                    evaluation = existing.evaluation
                } else {
                    evaluation = evaluateDrag(captured, rawDelta)
                }
                onDragEnded(captured, rawDelta, evaluation, reduceMotion)
            }
    }
}
