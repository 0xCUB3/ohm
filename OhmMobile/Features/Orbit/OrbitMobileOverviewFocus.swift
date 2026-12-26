import UIKit

/// Hardware-composited ground veil over the tab overview that dims it while the
/// page is in front, avoiding a full-screen per-frame blur pass.
final class OrbitMobileOverviewFocus: UIVisualEffectView {
    // MARK: - Static Variables

    private static let maxDimOpacity: CGFloat = 0.55

    // MARK: - Variables

    private let scrim = UIView()

    // MARK: - Initializers

    override init(effect: UIVisualEffect?) {
        super.init(effect: nil)
        isUserInteractionEnabled = false
        isHidden = true
        accessibilityElementsHidden = true
        scrim.frame = contentView.bounds
        scrim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrim.backgroundColor = OrbitMobileTokens.canvas
        scrim.alpha = 0
        scrim.isUserInteractionEnabled = false
        scrim.isAccessibilityElement = false
        scrim.accessibilityElementsHidden = true
        contentView.addSubview(scrim)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - Actions

    /// Holds the overview as clear as `clarity`, from 0 (dimmed) to 1 (clear).
    func hold(at clarity: CGFloat) {
        let clamped = min(1, max(0, clarity))
        isHidden = false
        accessibilityElementsHidden = true
        scrim.alpha = Self.maxDimOpacity * (1 - clamped)
    }

    /// Leaves nothing over the overview.
    func clear() {
        scrim.layer.removeAllAnimations()
        scrim.alpha = 0
        isHidden = true
        accessibilityElementsHidden = true
    }

    override func willMove(toWindow window: UIWindow?) {
        super.willMove(toWindow: window)
        if window == nil { clear() }
    }
}
