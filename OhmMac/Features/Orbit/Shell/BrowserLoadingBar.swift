import SwiftUI

/// How far a page has loaded, as a bar that fills and then fades. Core
/// Animation moves it, so the app draws nothing while a page arrives, when the
/// main thread has better things to do.
struct BrowserLoadingBar: NSViewRepresentable {
    let page: BrowserPage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> BrowserLoadingBarView { BrowserLoadingBarView() }

    func updateNSView(_ view: BrowserLoadingBarView, context: Context) {
        view.show(
            page?.showsLoading == true ? page?.estimatedProgress : nil, of: page.map(ObjectIdentifier.init),
            animated: !reduceMotion)
    }
}

final class BrowserLoadingBarView: NSView {
    // MARK: - Variables

    private let bar = CALayer()
    private var progress: CGFloat?
    private var page: ObjectIdentifier?

    // MARK: - Initializers

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        bar.anchorPoint = CGPoint(x: 0, y: 0.5)
        bar.opacity = 0
        layer?.addSublayer(bar)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - Actions

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        move(over: 0) { place(progress ?? 0) }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            bar.backgroundColor = NSColor.controlAccentColor.cgColor
        }
    }

    /// Fills the bar to `next`, or finishes it when the page has loaded. Another page's bar is simply there.
    func show(_ next: Double?, of page: ObjectIdentifier?, animated: Bool) {
        let next = next.map { CGFloat(min(1, max(0.04, $0))) }
        guard next != progress || page != self.page else { return }
        let isSamePage = page == self.page
        let hadStarted = progress != nil
        self.page = page
        progress = next
        guard let next else {
            guard isSamePage, animated else { return move(over: 0) { bar.opacity = 0 } }
            move(over: 0.12) { place(1) }
            return move(over: 0.3) { bar.opacity = 0 }
        }
        if !hadStarted || !isSamePage { move(over: 0) { place(isSamePage ? 0 : next) } }
        move(over: animated && isSamePage ? 0.2 : 0) {
            bar.opacity = 1
            place(next)
        }
    }

    private func place(_ fraction: CGFloat) {
        bar.position = CGPoint(x: 0, y: bounds.midY)
        bar.bounds = CGRect(x: 0, y: 0, width: bounds.width * fraction, height: bounds.height)
        bar.cornerRadius = bounds.height / 2
    }

    private func move(over duration: TimeInterval, _ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(duration)
        CATransaction.setDisableActions(duration == 0)
        change()
        CATransaction.commit()
    }
}
