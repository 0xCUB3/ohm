import SwiftUI

// MARK: - Shared Tactile Physics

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
        return sign * (1 - (1 / ((abs(overshoot) * rubberBandCoefficient / limit) + 1))) * limit
    }

    /// Evaluates a resize drag with rubber-band limits, magnetic default snap, and optional collapse arming.
    static func evaluatePanelWidth(
        start: CGFloat,
        translation: CGFloat,
        range: ClosedRange<CGFloat>,
        defaultWidth: CGFloat,
        collapseThreshold: CGFloat? = nil,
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
            zone = (collapseThreshold.map { raw <= minW - $0 } ?? false) ? .collapseArmed : .minLimit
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
        case interior, snapTarget, minLimit, maxLimit, collapseArmed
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
        var zone: OrbitResizePhysics.Zone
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

    private var isDragging: Bool { panelDrag != nil || externalIsDragging }
    private var isAtMinLimit: Bool { panelDrag?.isAtMinLimit ?? externalIsAtMinLimit }
    private var isAtMaxLimit: Bool { panelDrag?.isAtMaxLimit ?? externalIsAtMaxLimit }
    private var showsHairline: Bool { isDragging || showsHoverHairline }

    private var cursorDirections: HorizontalDirection.Set {
        if isAtMinLimit && !isAtMaxLimit { return invertDirections ? .leading : .trailing }
        if isAtMaxLimit && !isAtMinLimit { return invertDirections ? .trailing : .leading }
        return .all
    }

    private var panelHairlineColor: Color {
        if panelDrag?.zone == .collapseArmed {
            return OrbitTokens.primaryInk(for: colorScheme).opacity(0.42)
        }
        return OrbitTokens.hairlineDivider(for: colorScheme).opacity(isDragging ? 1.0 : 0.85)
    }

    private var panelAccessibilityValue: String {
        guard let config = panelConfig, let drag = panelDrag else { return accessibilityValueText }
        let evaluation = evaluate(config: config, start: drag.startWidth, translation: drag.translation)
        return "\(Int(evaluation.committedWidth.rounded())) points"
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
    ///
    /// - Parameter currentWidth: Must be the resting/stored width, excluding any live drag override.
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
            .accessibilityIdentifier(accessibilityIdentifierText ?? "")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: onAdjust(panelConfig != nil ? 16 : 0.05)
                case .decrement: onAdjust(panelConfig != nil ? -16 : -0.05)
                @unknown default: break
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
        }
        .frame(width: OrbitResizePhysics.hitWidth)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .pointerStyle(.columnResize(directions: cursorDirections))
        .onHover { handleHoverChange($0) }
        .onChange(of: panelDrag) { _, drag in
            guard let config = panelConfig else { return }
            guard let drag else {
                if config.liveWidth?.wrappedValue != nil {
                    withAnimation(reduceMotion ? nil : OrbitTokens.morphSpring) {
                        config.liveWidth?.wrappedValue = nil
                    }
                }
                return
            }
            let evaluation = evaluate(config: config, start: drag.startWidth, translation: drag.translation)
            config.liveWidth?.wrappedValue = Double(evaluation.visualWidth)
        }
        .onTapGesture(count: 2) {
            withAnimation(reduceMotion ? nil : OrbitTokens.morphSpring) {
                panelConfig?.liveWidth?.wrappedValue = nil
                onDoubleClick()
            }
        }
    }

    // MARK: - Actions

    private func panelDragGesture(config: PanelConfig) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .updating($panelDrag) { value, state, _ in
                let start = state?.startWidth ?? config.currentWidth
                let previousZone = state?.zone ?? evaluate(config: config, start: start, translation: 0).zone
                let rawDelta = config.invertDelta ? -value.translation.width : value.translation.width
                let evaluation = evaluate(config: config, start: start, translation: rawDelta)
                if evaluation.zone != previousZone && evaluation.zone != .interior {
                    MainActor.assumeIsolated { OrbitHaptics.alignment() }
                }
                state = PanelDragState(
                    startWidth: start,
                    translation: rawDelta,
                    zone: evaluation.zone,
                    isAtMinLimit: evaluation.isAtMinLimit,
                    isAtMaxLimit: evaluation.isAtMaxLimit
                )
            }
            .onEnded { value in
                let rawDelta = config.invertDelta ? -value.translation.width : value.translation.width
                let evaluation = evaluate(config: config, start: config.currentWidth, translation: rawDelta)
                if evaluation.zone == .collapseArmed, let onCollapse = config.onCollapse {
                    // Caller owns the collapse animation and clears liveWidth inside that transaction.
                    onCollapse()
                    return
                }
                let committed = Double(evaluation.committedWidth)
                let commit = {
                    config.liveWidth?.wrappedValue = nil
                    if config.width.wrappedValue != committed { config.width.wrappedValue = committed }
                }
                if evaluation.zone == .minLimit || evaluation.zone == .maxLimit {
                    withAnimation(reduceMotion ? nil : OrbitTokens.morphSpring, commit)
                } else {
                    commit()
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
        cancelHoverDwell()
        guard hovering else {
            showsHoverHairline = false
            return
        }
        guard !isDragging else { return }
        hoverDwellTask = Task { @MainActor in
            try? await Task.sleep(for: OrbitResizePhysics.hoverDwellDelay)
            guard !Task.isCancelled, isHovered else { return }
            showsHoverHairline = true
        }
    }

    private func cancelHoverDwell() {
        hoverDwellTask?.cancel()
        hoverDwellTask = nil
    }
}
