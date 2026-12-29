import SwiftUI
import UIKit

/// Animates the tab overview opening and closing using a UIKit flying card face.
@Observable
@MainActor
final class OrbitMobileOverviewTransition {
    // MARK: - Types

    enum Phase {
        case closed
        case interactive
        case opening
        case open
        case closing
        var isOpenOrOpening: Bool { self == .open || self == .opening }
        var hidesPage: Bool { isOpenOrOpening || self == .closing }
    }

    private struct Picture {
        let view: UIView
        let size: CGSize
        var band: CGFloat = 0
    }

    // MARK: - Static Variables

    private static let duration: TimeInterval = 0.36
    private static let backScale: CGFloat = 0.93

    // MARK: - Variables

    @ObservationIgnored let drag = OrbitMobilePageDrag()
    @ObservationIgnored weak var grid: OrbitMobileOverviewGridController?
    @ObservationIgnored weak var focus: OrbitMobileOverviewFocus?
    @ObservationIgnored weak var hostView: UIView?
    @ObservationIgnored weak var pageView: UIView?
    @ObservationIgnored private unowned let model: MobileBrowserRootModel
    @ObservationIgnored private var animator: UIViewPropertyAnimator?
    @ObservationIgnored private var flying: OrbitMobileCardFace?
    @ObservationIgnored private var heldPicture: Picture?
    @ObservationIgnored private var generation = 0
    private(set) var phase: Phase
    private(set) var hiddenTabID: UUID?
    private(set) var pageBarOpacity: Double
    private(set) var overviewBarOpacity: Double
    var canOpen: Bool { !model.selectedSpaceIsLocked && !phase.isOpenOrOpening }
    private var reducesMotion: Bool { UIAccessibility.isReduceMotionEnabled }

    // MARK: - Initializers

    init(model: MobileBrowserRootModel) {
        self.model = model
        let isOpen = model.presentation.surface == .overview
        phase = isOpen ? .open : .closed
        pageBarOpacity = isOpen ? 0 : 1
        overviewBarOpacity = isOpen ? 1 : 0
        drag.overview = self
    }

    // MARK: - Actions - Finger

    func pull(to progress: CGFloat) {
        if phase == .closed, progress > 0 {
            generation += 1
            if model.browser.shownTab?.surface != .webPage { heldPicture = pagePicture() }
            phase = .interactive
            hiddenTabID = model.browser.shownTab?.id
            grid?.applyVisibility(for: .interactive)
            hiddenTabID.map { grid?.reveal($0) }
        }
        guard phase == .interactive else { return }
        pageBarOpacity = max(0, 1 - progress * 2.4)
        overviewBarOpacity = model.isWide ? 0 : max(0, (progress - 0.35) / 0.65)
        focus?.hold(at: progress * 0.25)
        placeGrid(isBack: true, alpha: progress)
    }

    func letGo() { if phase == .interactive { rest(.closed) } }

    // MARK: - Actions - Opening

    func followPresentation() {
        let isShown = model.presentation.surface == .overview
        guard isShown != phase.isOpenOrOpening else { return }
        if isShown {
            open()
        } else if case .browsing = model.presentation.surface {
            close()
        } else {
            interrupt()
            rest(.closed)
        }
    }

    func open(from frame: CGRect? = nil, velocity: CGVector = .zero) {
        guard canOpen else { return }
        let picture = heldPicture ?? pagePicture()
        let left = interrupt()
        let isHeld = phase == .interactive
        let tab = model.browser.shownTab
        let wasRevealed = isHeld && tab?.id == hiddenTabID
        phase = .opening
        hiddenTabID = tab?.id
        grid?.applyVisibility(for: .opening)
        if model.presentation.surface != .overview { model.send(.showOverview) }
        if let page = model.selectedPage { model.tabPictures.capture(page) }
        if !wasRevealed { tab.map { grid?.reveal($0.id) } }
        showBars(ofPage: false)
        let place = pageFrame()
        let start = left ?? place.flatMap { place in frame?.offsetBy(dx: place.minX, dy: place.minY) } ?? place
        let target = tab.flatMap { cardFrame(of: $0.id) }
        let radius = frame.flatMap { frame in
            place.map { OrbitMobileTokens.pageCornerRadius * frame.width / $0.width }
        }
        let card = start.flatMap { fly(picture, from: $0, isCard: false, cornerRadius: radius ?? pageCornerRadius) }
        card?.closeButton.isHidden = tab?.placement.isDurable != false
        card?.closeButton.alpha = 0
        if !isHeld {
            placeGrid(isBack: true, alpha: 1)
            if left == nil { focus?.hold(at: 0) }
        }
        move(.open, velocity: velocity) { [self] in
            placeGrid(isBack: false, alpha: 1)
            focus?.hold(at: 1)
            if let target {
                card?.closeButton.alpha = 1
                card?.land(in: target, isCard: true)
            } else {
                card?.alpha = 0
            }
        } rested: { [model] in
            model.tabPictures.pendingTabID == nil ? 0 : 0.15
        }
    }

    // MARK: - Actions - Closing

    func close(to tabID: UUID? = nil) {
        guard phase.isOpenOrOpening else { return }
        let shownID = model.browser.shownTab?.id
        let targetID = tabID ?? shownID
        targetID.map { grid?.reveal($0) }
        let left = interrupt()
        let start = (targetID == hiddenTabID ? left : nil) ?? targetID.flatMap(cardFrame(of:))
        let picture = targetID.flatMap(cardPicture(of:))
        let isClosable = targetID.flatMap { model.browser.shownSpace?.shownTab($0) }?.placement.isDurable == false
        phase = .closing
        hiddenTabID = targetID
        grid?.applyVisibility(for: .closing)
        if let tabID, tabID != shownID { model.selectTab(tabID) }
        if model.presentation.surface == .overview { model.send(.close) }
        guard case .browsing = model.presentation.surface else { return rest(.closed) }
        showBars(ofPage: true)
        let place = pageFrame()
        let card = (start ?? place).flatMap { fly(picture, from: $0, isCard: true) }
        card?.closeButton.isHidden = !isClosable
        card?.alpha = start == nil ? 0 : 1
        move(.closed) { [self] in
            placeGrid(isBack: true, alpha: 0)
            focus?.hold(at: 0)
            card?.closeButton.alpha = 0
            card?.alpha = 1
            if let place { card?.land(in: place, isCard: false, cornerRadius: pageCornerRadius) }
        } rested: {
            targetID == shownID ? 0 : 0.08
        }
    }

    // MARK: - Actions - Moving

    private func move(
        _ end: Phase, velocity: CGVector = .zero, animations: @escaping () -> Void,
        rested: @escaping () -> TimeInterval
    ) {
        let started = generation
        let timing: any UITimingCurveProvider =
            reducesMotion
            ? UICubicTimingParameters(animationCurve: .easeOut)
            : UISpringTimingParameters(dampingRatio: 0.9, initialVelocity: velocity)
        let animator = UIViewPropertyAnimator(
            duration: reducesMotion ? Self.duration / 2 : Self.duration, timingParameters: timing)
        animator.addAnimations(animations)
        animator.addCompletion { [weak self] _ in
            guard let self, generation == started else { return }
            rest(end)
            let card = flying
            UIView.animate(withDuration: 0.12, delay: rested()) {
                card?.alpha = 0
            } completion: { _ in
                card?.removeFromSuperview()
            }
        }
        self.animator = animator
        animator.startAnimation()
    }

    @discardableResult private func interrupt() -> CGRect? {
        generation += 1
        let frame = animator?.isRunning == true && !reducesMotion ? flying?.layer.presentation()?.frame : nil
        animator?.stopAnimation(true)
        animator = nil
        flying?.removeFromSuperview()
        flying = nil
        return frame
    }

    private func rest(_ end: Phase) {
        phase = end
        hiddenTabID = nil
        heldPicture = nil
        (pageBarOpacity, overviewBarOpacity) = end == .open ? (0, 1) : (1, 0)
        focus?.clear()
        grid?.applyVisibility(for: end)
        placeGrid(isBack: false, alpha: 1)
    }

    private func showBars(ofPage isPage: Bool) {
        withAnimation(.easeOut(duration: 0.1)) { if isPage { overviewBarOpacity = 0 } else { pageBarOpacity = 0 } }
        withAnimation(.easeOut(duration: 0.2).delay(isPage ? 0.14 : 0.06)) {
            if isPage { pageBarOpacity = 1 } else { overviewBarOpacity = 1 }
        }
    }

    private func placeGrid(isBack: Bool, alpha: CGFloat) {
        let scale = isBack && !reducesMotion ? Self.backScale : 1
        grid?.collectionView.transform = CGAffineTransform(scaleX: scale, y: scale)
        grid?.collectionView.alpha = alpha
    }

    // MARK: - Actions - Flying Card

    private func fly(
        _ picture: Picture?, from frame: CGRect, isCard: Bool,
        cornerRadius: CGFloat = OrbitMobileTokens.cardCornerRadius
    ) -> OrbitMobileCardFace? {
        guard let hostView, let picture else { return nil }
        let card = OrbitMobileCardFace(isFlying: true)
        card.show(picture.view, size: picture.size, band: picture.band)
        card.land(in: frame, isCard: isCard, cornerRadius: cornerRadius)
        hostView.addSubview(card)
        flying = card
        return card
    }

    private var pageCornerRadius: CGFloat {
        guard let window = hostView?.window, window.safeAreaInsets.bottom > 0 else { return 0 }
        return model.isWide ? OrbitMobileTokens.wideCornerRadius : OrbitMobileTokens.pageCornerRadius
    }

    private func pageFrame() -> CGRect? {
        guard let hostView, let pageView, pageView.window != nil, pageView.bounds.width > 1 else { return nil }
        return pageView.convert(pageView.bounds, to: hostView)
    }

    private func cardFrame(of tabID: UUID) -> CGRect? {
        guard !reducesMotion, let hostView, let grid,
            let path = grid.dataSource.indexPath(for: .tab(tabID)),
            let attributes = grid.collectionView.layoutAttributesForItem(at: path),
            let container = grid.collectionView.superview
        else { return nil }
        let collectionView = grid.collectionView
        let labelHeight = OrbitMobileOverviewCell.labelHeight(for: collectionView.traitCollection)
        let faceHeight = max(0, attributes.frame.height - labelHeight)
        let originInContainer = CGPoint(
            x: collectionView.center.x - collectionView.bounds.width * collectionView.layer.anchorPoint.x
                + attributes.frame.minX - collectionView.bounds.minX,
            y: collectionView.center.y - collectionView.bounds.height * collectionView.layer.anchorPoint.y
                + attributes.frame.minY - collectionView.bounds.minY)
        let frameInContainer = CGRect(
            origin: originInContainer, size: CGSize(width: attributes.frame.width, height: faceHeight))
        return container.convert(frameInContainer, to: hostView)
    }

    // MARK: - Actions - Pictures

    private func cardPicture(of tabID: UUID) -> Picture? {
        if let image = model.tabPictures[tabID] {
            return Picture(view: UIImageView(image: image), size: image.size, band: model.tabPictures.band(of: tabID))
        }
        if tabID == model.browser.shownTab?.id, let page = pagePicture() { return page }
        if grid?.face(of: tabID) == nil { grid?.collectionView.layoutIfNeeded() }
        guard let shown = grid?.face(of: tabID)?.picture, let copy = shown.snapshotView(afterScreenUpdates: false)
        else { return nil }
        return Picture(view: copy, size: shown.bounds.size)
    }

    private func pagePicture() -> Picture? {
        guard let place = pageFrame(), let hostView, let window = hostView.window else { return nil }
        var shown = CGRect(origin: .zero, size: place.size)
        var band: CGFloat = 0
        let background: UIColor
        let copy: UIView?
        if let page = model.selectedPage, model.browser.shownTab?.surface == .webPage,
            model.presentedSplitMembers.count < 2
        {
            background = page.underPageColor ?? .systemBackground
            copy = page.webView.snapshotView(afterScreenUpdates: false)
            band = page.webView.obscuredContentInsets.top / place.width
        } else if phase == .closed {
            if !model.isWide {
                shown.size.height -= window.safeAreaInsets.bottom + OrbitMobileTokens.iphoneCapsuleHeight + 18
            }
            background = .systemGroupedBackground
            copy = window.resizableSnapshotView(
                from: CGRect(origin: hostView.convert(place, to: window).origin, size: shown.size),
                afterScreenUpdates: false, withCapInsets: .zero)
        } else {
            return nil
        }
        guard let copy else { return nil }
        let view = UIView(frame: CGRect(origin: .zero, size: place.size))
        view.backgroundColor = background
        copy.frame = shown
        copy.autoresizingMask = [.flexibleWidth, .flexibleHeight, .flexibleBottomMargin]
        view.addSubview(copy)
        return Picture(view: view, size: place.size, band: band)
    }
}
