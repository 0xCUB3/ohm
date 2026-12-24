import QuartzCore
import SwiftUI

/// Quiet minimal progress ring rendered inside the favicon slot while a page
/// loads or an Ask tab is running. Reduce Motion shows a calm static arc.
/// Core Animation turns it, so the app draws nothing meanwhile.
struct OrbitQuietProgressRing: View {
    var size: CGFloat = 14
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        OrbitProgressRing(turns: !reduceMotion).frame(width: size, height: size)
    }
}

#if os(macOS)
    private struct OrbitProgressRing: NSViewRepresentable {
        let turns: Bool

        func makeNSView(context: Context) -> OrbitProgressRingView { OrbitProgressRingView(frame: .zero) }
        func updateNSView(_ view: OrbitProgressRingView, context: Context) { view.turns = turns }
    }

    private final class OrbitProgressRingView: NSView {
        private let ring = OrbitProgressRingLayers()
        var turns = true { didSet { if turns != oldValue { ring.turn(turns) } } }

        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            wantsLayer = true
            if let layer { ring.enter(layer) }
            ring.turn(turns)
        }

        override func layout() {
            super.layout()
            ring.fit(bounds)
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            effectiveAppearance.performAsCurrentDrawingAppearance { ring.color(NSColor.labelColor.cgColor) }
        }
    }
#else
    private struct OrbitProgressRing: UIViewRepresentable {
        let turns: Bool

        func makeUIView(context: Context) -> OrbitProgressRingView { OrbitProgressRingView(frame: .zero) }
        func updateUIView(_ view: OrbitProgressRingView, context: Context) { view.turns = turns }
    }

    private final class OrbitProgressRingView: UIView {
        private let ring = OrbitProgressRingLayers()
        var turns = true { didSet { if turns != oldValue { ring.turn(turns) } } }

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in view.color() }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            ring.enter(layer)
            color()
            ring.turn(turns)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            ring.fit(bounds)
        }

        private func color() { ring.color(UIColor.label.resolvedColor(with: traitCollection).cgColor) }
    }
#endif

/// The ring's track and the arc that turns on it, whose tail fades out behind
/// its head.
@MainActor
private final class OrbitProgressRingLayers {
    private static let lineWidth: CGFloat = 1.5

    private let track = CAShapeLayer()
    private let arc = CAGradientLayer()
    private let shape = CAShapeLayer()

    init() {
        track.fillColor = nil
        track.lineWidth = Self.lineWidth
        shape.fillColor = nil
        shape.strokeColor = CGColor(gray: 0, alpha: 1)
        shape.lineWidth = Self.lineWidth
        shape.lineCap = .round
        shape.strokeStart = 0.05
        shape.strokeEnd = 0.72
        arc.type = .conic
        arc.startPoint = CGPoint(x: 0.5, y: 0.5)
        arc.endPoint = CGPoint(x: 1, y: 0.5)
        arc.locations = [0.05, 0.72, 0.85, 0.85]
        arc.mask = shape
    }

    func enter(_ layer: CALayer) {
        guard track.superlayer !== layer else { return }
        layer.addSublayer(track)
        layer.addSublayer(arc)
    }

    func fit(_ bounds: CGRect) {
        guard shape.path?.boundingBox != bounds else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let path = CGPath(ellipseIn: bounds, transform: nil)
        // The line lies half outside the ring's own bounds.
        let room = bounds.insetBy(dx: -Self.lineWidth, dy: -Self.lineWidth)
        for layer in [track, arc, shape] {
            layer.bounds = room
            layer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        }
        shape.position = CGPoint(x: room.midX, y: room.midY)
        track.path = path
        shape.path = path
        CATransaction.commit()
    }

    func color(_ color: CGColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        track.strokeColor = color.copy(alpha: 0.1 * color.alpha)
        let head = color.copy(alpha: 0.7 * color.alpha) ?? color
        let tail = color.copy(alpha: 0) ?? color
        arc.colors = [tail, head, head, tail]
        CATransaction.commit()
    }

    func turn(_ turns: Bool) {
        guard turns else { return arc.removeAnimation(forKey: "turn") }
        guard arc.animation(forKey: "turn") == nil else { return }
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        turn.toValue = 2 * CGFloat.pi
        turn.duration = 0.85
        turn.repeatCount = .infinity
        turn.isRemovedOnCompletion = false
        arc.add(turn, forKey: "turn")
    }
}
