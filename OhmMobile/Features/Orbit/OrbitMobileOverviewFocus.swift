import UIKit

/// The glass over the tab overview that takes it out of focus while the page
/// is in front. One animator has the blur, which a finger holds anywhere along
/// its way, and the page then takes the rest of it.
final class OrbitMobileOverviewFocus: UIVisualEffectView {
    // MARK: - Static Variables

    private static let blur = UIBlurEffect(style: .systemThinMaterial)

    // MARK: - Variables

    private var animator: UIViewPropertyAnimator?

    // MARK: - Actions

    /// Holds the overview as sharp as `clarity`, from 0 to 1.
    func hold(at clarity: CGFloat) {
        if animator == nil {
            effect = Self.blur
            let animator = UIViewPropertyAnimator(duration: 0.3, curve: .easeOut) { self.effect = nil }
            animator.pausesOnCompletion = true
            self.animator = animator
        }
        animator?.fractionComplete = clarity
    }

    /// Goes all the way in or out of focus from where it is.
    func settle(isSharp: Bool) {
        if animator == nil { hold(at: isSharp ? 0 : 1) }
        animator?.isReversed = !isSharp
        animator?.continueAnimation(withTimingParameters: nil, durationFactor: 1)
    }

    /// Leaves nothing over the overview.
    func clear() {
        guard let animator else { return }
        animator.stopAnimation(true)
        self.animator = nil
        // An animator stopped on its way leaves the blur as it was drawn then, though the effect is long nil.
        effect = Self.blur
        effect = nil
    }

    override func willMove(toWindow window: UIWindow?) {
        super.willMove(toWindow: window)
        // An animator can't go while it is paused.
        if window == nil { clear() }
    }
}
