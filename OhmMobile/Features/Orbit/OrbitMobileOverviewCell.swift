import SwiftUI
import UIKit

/// An open tab's card in the tab overview, with its name under it. Swiped to
/// the leading edge it closes, as Safari's does.
///
/// It follows its own tab, so a new title, icon or picture redraws one card.
final class OrbitMobileOverviewCell: UICollectionViewCell {
    // MARK: - Static Variables

    private static let labelSpacing: CGFloat = 7
    /// How far ahead of the finger its speed counts, in seconds, and the share
    /// of its width a card has to be headed out by to close.
    private static let lookahead: CGFloat = 0.2
    private static let closeShare: CGFloat = 0.5

    // MARK: - Variables

    let face = OrbitMobileCardFace()
    /// The face and the name under it, which a swipe moves within the cell.
    private let card = UIView()
    private let label = OrbitMobileCardLabel().configuration.makeContentView()
    private let swipe = UIPanGestureRecognizer()
    private var tab: TabStateModel?
    private weak var model: MobileBrowserRootModel?
    /// Moves the card by so many places, or answers nil where there is none.
    private var move: (Int) -> (() -> Void)? = { _ in nil }

    private var canClose: Bool { tab?.placement.isDurable == false }

    // MARK: - Initializers

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(card)
        card.addSubview(face)
        card.addSubview(label)
        face.closeButton.addAction(UIAction { [weak self] _ in self?.close() }, for: .touchUpInside)
        swipe.addTarget(self, action: #selector(followSwipe))
        swipe.maximumNumberOfTouches = 1
        swipe.delegate = self
        contentView.addGestureRecognizer(swipe)
        isAccessibilityElement = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - Actions - Tab

    func show(_ tab: TabStateModel, in model: MobileBrowserRootModel, move: @escaping (Int) -> (() -> Void)?) {
        if self.tab?.id != tab.id {
            face.show(nil)
            // Not as the cell is let go of, which is while its last card is still on its way out.
            card.layer.removeAllAnimations()
            slide(to: 0)
        }
        (self.tab, self.model, self.move) = (tab, model, move)
        label.configuration = OrbitMobileCardLabel(tab: tab, model: model).configuration
        setNeedsUpdateProperties()
    }

    override func updateProperties() {
        super.updateProperties()
        guard let tab, let model else { return }
        if let picture = model.tabPictures[tab.id] {
            face.show(picture, band: model.tabPictures.band(of: tab.id))
        } else if model.tabPictures.isKept(tab.id) {
            model.tabPictures.prefetch([tab.id])
        } else if face.picture == nil || face.picture is UIImageView {
            face.show(
                UIHostingConfiguration {
                    OrbitMobileTabFavicon(
                        tab: tab, favicons: model.browser.core.state.favicons, size: 44, cornerRadius: 10)
                }.makeContentView())
        }
        let isShown = tab.id == model.browser.shownTab?.id
        face.isSelected = isShown
        face.isHidden = tab.id == model.overview.hiddenTabID
        face.closeButton.isHidden = !canClose
        swipe.isEnabled = canClose

        let title = OrbitMobileTokens.title(for: tab, chat: model.shownChat)
        accessibilityLabel = title
        accessibilityTraits = isShown ? [.button, .selected] : .button
        accessibilityCustomActions = [
            canClose ? (String(localized: "Close \(title)"), close) : nil,
            move(-1).map { (String(localized: "Move Earlier"), $0) },
            move(1).map { (String(localized: "Move Later"), $0) },
        ].compactMap { action in
            action.map { name, perform in
                UIAccessibilityCustomAction(name: name) { _ in
                    perform()
                    return true
                }
            }
        }
    }

    // MARK: - Actions - Layout

    /// The room under a card for its tab's name.
    static func labelHeight(for traits: UITraitCollection) -> CGFloat {
        let line = UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: traits).lineHeight
        return ceil(labelSpacing + line * (traits.preferredContentSizeCategory.isAccessibilityCategory ? 2 : 1) + 4)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let labelHeight = Self.labelHeight(for: traitCollection)
        let size = contentView.bounds.size
        // Its frame is where a swipe has it.
        card.bounds.size = size
        card.center = CGPoint(x: size.width / 2, y: size.height / 2)
        face.frame = CGRect(x: 0, y: 0, width: size.width, height: size.height - labelHeight)
        label.frame = CGRect(
            x: 0, y: face.frame.maxY + Self.labelSpacing, width: size.width, height: labelHeight - Self.labelSpacing)
    }

    // MARK: - Actions - Closing

    private func close() {
        guard let tab else { return }
        UIImpactFeedbackGenerator(style: .light, view: self).impactOccurred()
        model?.closeTab(tab.id)
    }

    @objc private func followSwipe() {
        let distance = swipe.translation(in: self).x
        let velocity = swipe.velocity(in: self).x
        switch swipe.state {
        case .began, .changed:
            // The other way there is nothing to do, so the card holds on.
            slide(to: distance < 0 ? distance : OrbitMobilePageDrag.band(distance, limit: 42))
        case .ended where distance < 0 && distance + velocity * Self.lookahead < -bounds.width * Self.closeShare:
            // The card itself goes on out of the window while the others take its place.
            UIView.animate(springDuration: 0.3) { slide(to: -frame.maxX) }
            close()
        case .ended, .cancelled, .failed:
            UIView.animate(springDuration: 0.3, bounce: 0.1) { slide(to: 0) }
        default: break
        }
    }

    private func slide(to offset: CGFloat) {
        card.transform = CGAffineTransform(translationX: offset, y: 0)
        layer.zPosition = offset == 0 ? 0 : 1
    }
}

// MARK: - UIGestureRecognizerDelegate

extension OrbitMobileOverviewCell: UIGestureRecognizerDelegate {
    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard recognizer === swipe else { return super.gestureRecognizerShouldBegin(recognizer) }
        let velocity = swipe.velocity(in: self)
        return abs(velocity.x) > abs(velocity.y) * 1.25
    }
}

/// A tab's icon and name, under its card, or nothing for a card without a tab yet.
private struct OrbitMobileCardLabel: View {
    var tab: TabStateModel?
    var model: MobileBrowserRootModel?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var configuration: any UIContentConfiguration { UIHostingConfiguration { self }.margins(.all, 0) }

    var body: some View {
        if let tab, let model {
            HStack(spacing: 5) {
                OrbitMobileTabFavicon(tab: tab, favicons: model.browser.core.state.favicons, size: 16, cornerRadius: 4)
                Text(verbatim: OrbitMobileTokens.title(for: tab, chat: model.shownChat))
                    .font(.footnote.weight(.semibold))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.horizontal, 4)
        }
    }
}
