import ObjectiveC
import SwiftUI

/// Flies the shown page into its card as the tabs come up, and a card out to the page as they go. Only the stage says
/// whether the tabs are up. Without a picture to fly, or with less motion, they fade.
@Observable
@MainActor
final class VersoTabsZoom: OrbitMobileOverviewHost {
    // MARK: - Static Variables

    private static let duration: TimeInterval = 0.36
    private static let backScale: CGFloat = 0.93
    private static var key: UInt8 = 0

    // MARK: - Variables

    let drag = VersoPillDrag()
    @ObservationIgnored weak var grid: OrbitMobileOverviewGridController?
    /// Where the page lies in the window.
    @ObservationIgnored weak var pageView: UIView?
    @ObservationIgnored private unowned let model: MobileBrowserRootModel
    @ObservationIgnored private var card: OrbitMobileCardFace?
    @ObservationIgnored private var animator: UIViewPropertyAnimator?
    @ObservationIgnored private var velocity = CGVector.zero
    private(set) var hiddenTabID: UUID?
    let showsCards = true
    var isLeaving: Bool { if case .tabs = model.stage { false } else { true } }
    var isAtRest: Bool { card == nil && !isLeaving }

    // MARK: - Initializers

    private init(model: MobileBrowserRootModel) { self.model = model }

    /// The one that the window's page and its tabs share.
    static func of(_ model: MobileBrowserRootModel) -> VersoTabsZoom {
        if let zoom = objc_getAssociatedObject(model, &key) as? VersoTabsZoom { return zoom }
        let zoom = VersoTabsZoom(model: model)
        objc_setAssociatedObject(model, &key, zoom, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return zoom
    }

    // MARK: - Actions - Moves

    /// Goes to the tabs, from where a finger left the page if one had it.
    func open(from frame: CGRect? = nil, velocity: CGSize = .zero) {
        guard case .web = model.stage else { return }
        finish()
        if let place = pageFrame, !model.selectedSpaceIsLocked {
            let start = frame?.offsetBy(dx: place.minX, dy: place.minY) ?? place
            fly(from: start, isCard: false, cornerRadius: cornerRadius * start.width / place.width) {
                showPage(at: start, on: $0)
            }
            self.velocity = CGVector(dx: velocity.width / place.width, dy: velocity.height / place.height)
            hiddenTabID = model.shownWebTabID
        }
        model.selectedPage.map(model.tabPictures.capture)
        // A lifted page already has the ground of the tabs behind it.
        withAnimation(frame == nil ? .easeOut(duration: 0.2) : nil) { model.go(.tabs) }
    }

    /// Lands the page in its card.
    func cardsDidLayOut() {
        guard let card, let hiddenTabID, !isLeaving else { return }
        grid?.reveal(hiddenTabID)
        let target = cardFrame(of: hiddenTabID)
        card.closeButton.isHidden = model.browser.shownTab?.placement.isDurable != false
        card.closeButton.alpha = 0
        placeGrid(isBack: true)
        move { [self] in
            placeGrid(isBack: false)
            card.closeButton.alpha = 1
            if let target { card.land(in: target, isCard: true) } else { card.alpha = 0 }
        }
    }

    /// Goes to tab `tabID`, or back to the shown one.
    func close(to tabID: UUID?) {
        guard !isLeaving, let id = tabID ?? model.shownWebTabID else { return }
        grid?.reveal(id)
        let start = (id == hiddenTabID ? card?.layer.presentation()?.frame : nil) ?? cardFrame(of: id)
        finish()
        withAnimation(.easeOut(duration: 0.2)) {
            if id == model.shownWebTabID { model.go(.page) } else { model.selectTab(id) }
        }
        // A Settings tab opens as a sheet over the tabs.
        guard isLeaving, let start, let place = pageFrame, let picture = model.tabPictures[id] else { return }
        hiddenTabID = id
        let card = fly(from: start, isCard: true) { $0.show(picture, band: model.tabPictures.band(of: id)) }
        move { [self] in
            placeGrid(isBack: true)
            card?.closeButton.alpha = 0
            card?.land(in: place, isCard: false, cornerRadius: cornerRadius)
        }
        // The bar comes back as the last of the page goes.
        animator?.addAnimations({ card?.alpha = 0 }, delayFactor: 0.7)
    }

    // MARK: - Actions - Flight

    @discardableResult private func fly(
        from frame: CGRect, isCard: Bool, cornerRadius: CGFloat = OrbitMobileTokens.cardCornerRadius,
        picture: (OrbitMobileCardFace) -> Void
    ) -> OrbitMobileCardFace? {
        guard !UIAccessibility.isReduceMotionEnabled, let window = pageView?.window else { return nil }
        let card = OrbitMobileCardFace(isFlying: true)
        picture(card)
        card.land(in: frame, isCard: isCard, cornerRadius: cornerRadius)
        window.addSubview(card)
        self.card = card
        return card
    }

    private func move(_ animations: @escaping () -> Void) {
        let timing = UISpringTimingParameters(dampingRatio: 0.9, initialVelocity: velocity)
        let animator = UIViewPropertyAnimator(duration: Self.duration, timingParameters: timing)
        animator.addAnimations(animations)
        animator.addCompletion { [weak self] _ in self?.finish() }
        self.animator = animator
        animator.startAnimation()
    }

    private func finish() {
        animator?.stopAnimation(true)
        card?.removeFromSuperview()
        (animator, card, hiddenTabID, velocity) = (nil, nil, nil, .zero)
        placeGrid(isBack: false)
    }

    private func placeGrid(isBack: Bool) {
        let scale = isBack && !UIAccessibility.isReduceMotionEnabled ? Self.backScale : 1
        grid?.collectionView.transform = CGAffineTransform(scaleX: scale, y: scale)
    }

    // MARK: - Actions - Places

    private var cornerRadius: CGFloat {
        guard let window = pageView?.window, window.safeAreaInsets.bottom > 0 else { return 0 }
        return model.isWide ? OrbitMobileTokens.wideCornerRadius : OrbitMobileTokens.pageCornerRadius
    }

    private var pageFrame: CGRect? {
        pageView.flatMap { $0.window == nil || $0.bounds.width < 1 ? nil : $0.convert($0.bounds, to: nil) }
    }

    /// Where the card lies once the grid is at rest, which it may be on its way to.
    private func cardFrame(of tabID: UUID) -> CGRect? {
        guard let grid, grid.view.window != nil, let path = grid.dataSource.indexPath(for: .tab(tabID)),
            var frame = grid.collectionView.layoutAttributesForItem(at: path)?.frame
        else { return nil }
        let (bounds, traits) = (grid.collectionView.bounds, grid.collectionView.traitCollection)
        frame.size.height -= OrbitMobileOverviewCell.labelHeight(for: traits)
        return grid.view.convert(frame.offsetBy(dx: -bounds.minX, dy: -bounds.minY), to: nil)
    }

    /// Pictures the page as it lies at `frame`. Without a web view to ask, it is what the window shows over the bar.
    private func showPage(at frame: CGRect, on card: OrbitMobileCardFace) {
        guard let window = pageView?.window else { return }
        let view = UIView(frame: CGRect(origin: .zero, size: frame.size))
        var (shown, band) = (view.bounds, CGFloat(0))
        let page = model.selectedPage
        if let page {
            band = page.webView.obscuredContentInsets.top / page.webView.bounds.width
        } else {
            let bar = window.safeAreaInsets.bottom + OrbitMobileTokens.iphoneCapsuleHeight + 18
            shown.size.height -= bar * frame.width / window.bounds.width
        }
        let copy =
            page?.webView.snapshotView(afterScreenUpdates: false)
            ?? window.resizableSnapshotView(
                from: CGRect(origin: frame.origin, size: shown.size), afterScreenUpdates: false, withCapInsets: .zero)
        view.backgroundColor = page.map { $0.underPageColor ?? .systemBackground } ?? OrbitMobileTokens.canvas
        copy?.frame = shown
        copy?.autoresizingMask = [.flexibleWidth, .flexibleHeight, .flexibleBottomMargin]
        copy.map(view.addSubview)
        card.show(view, size: frame.size, band: band)
    }
}
