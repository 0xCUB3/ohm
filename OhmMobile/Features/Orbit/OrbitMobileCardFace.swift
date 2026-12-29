import UIKit

/// The face of a tab's card: a picture of its page, from the top, under a
/// close mark. A card in the tab overview has one, and so does the page on its
/// way between its card and the window, so either takes the other's place
/// without a change.
final class OrbitMobileCardFace: UIView {
    // MARK: - Static Variables

    private static let closeSize: CGFloat = 24
    private static let closeInset: CGFloat = 10

    // MARK: - Variables

    let closeButton = UIButton(configuration: .plain())
    private let clip = UIView()
    private let isFlying: Bool
    private(set) var picture: UIView?
    private var pictureSize = CGSize.zero
    /// The share of the picture's width that is blank along its top, which a card leaves out.
    private var band: CGFloat = 0
    private var isCard = true
    var isSelected = false { didSet { drawRim() } }

    /// The face's outline, for a menu or a drag to lift it by.
    var outline: UIBezierPath { UIBezierPath(roundedRect: bounds, cornerRadius: clip.layer.cornerRadius) }

    // MARK: - Initializers

    /// `isFlying` for the page on its way, whose shadow keeps to its shape as it changes.
    init(isFlying: Bool = false) {
        self.isFlying = isFlying
        super.init(frame: .zero)
        layer.shadowOffset = CGSize(width: 0, height: 4)
        layer.shadowRadius = 10
        layer.shadowOpacity = isFlying ? 0 : 0.14
        clip.backgroundColor = OrbitMobileTokens.cardSurface
        clip.clipsToBounds = true
        clip.layer.cornerCurve = .continuous
        clip.layer.cornerRadius = OrbitMobileTokens.cardCornerRadius
        addSubview(clip)

        closeButton.configuration?.image = UIImage(
            systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold))
        closeButton.configuration?.baseForegroundColor = .secondaryLabel
        closeButton.configuration?.background.visualEffect = UIBlurEffect(style: .systemChromeMaterial)
        closeButton.configuration?.background.backgroundColor = .clear
        closeButton.configuration?.background.strokeColor = UIColor.separator.withAlphaComponent(0.35)
        closeButton.configuration?.background.strokeWidth = 0.5
        closeButton.configuration?.cornerStyle = .capsule
        closeButton.configuration?.contentInsets = .zero
        addSubview(closeButton)
        if isFlying {
            isUserInteractionEnabled = false
            isAccessibilityElement = false
            accessibilityElementsHidden = true
            closeButton.isAccessibilityElement = false
        }
        drawRim()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (face: Self, _) in face.drawRim() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - Actions - Picture

    /// Shows `view`, which pictures something of `size`, or what stands for a page without a picture.
    func show(_ view: UIView?, size: CGSize = .zero, band: CGFloat = 0) {
        picture?.removeFromSuperview()
        picture = view
        (pictureSize, self.band) = (size, band)
        if let view { clip.addSubview(view) }
        setNeedsLayout()
    }

    func show(_ image: UIImage, band: CGFloat) {
        guard (picture as? UIImageView)?.image !== image else { return }
        show(UIImageView(image: image), size: image.size, band: band)
    }

    // MARK: - Actions - Layout

    /// Takes its place as a card, or as the page in the window, along with everything in it.
    func land(in frame: CGRect, isCard: Bool, cornerRadius: CGFloat = OrbitMobileTokens.cardCornerRadius) {
        self.frame = frame
        self.isCard = isCard
        clip.layer.cornerRadius = cornerRadius
        setNeedsLayout()
        layoutIfNeeded()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        clip.frame = bounds
        // The picture fills the card's width from the top, and its height where that leaves room under it.
        let hidden = isCard ? band * pictureSize.width : 0
        let scale =
            pictureSize.width > 0 && pictureSize.height > hidden
            ? max(bounds.width / pictureSize.width, bounds.height / (pictureSize.height - hidden)) : 0
        let size =
            scale > 0 ? CGSize(width: pictureSize.width * scale, height: pictureSize.height * scale) : bounds.size
        picture?.frame = CGRect(
            origin: CGPoint(x: (bounds.width - size.width) / 2, y: -hidden * scale), size: size)
        closeButton.frame = CGRect(
            x: bounds.width - Self.closeSize - Self.closeInset, y: Self.closeInset, width: Self.closeSize,
            height: Self.closeSize)
        if !isFlying { layer.shadowPath = outline.cgPath }
    }

    /// The close mark takes a finger from as far around it as the card's corner.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let takesClose = !closeButton.isHidden && closeButton.frame.insetBy(dx: -10, dy: -10).contains(point)
        return takesClose ? closeButton : super.hitTest(point, with: event)
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        if isSelected { drawRim() }
    }

    private func drawRim() {
        clip.layer.borderWidth = isSelected ? 2 : 0.5
        let color: UIColor = isSelected ? tintColor : .separator
        clip.layer.borderColor = color.resolvedColor(with: traitCollection).cgColor
    }
}
