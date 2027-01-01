import SwiftUI
import UIKit

/// Animates the tab overview opening and closing using a UIKit flying card face.
@Observable
@MainActor
final class OrbitMobileOverviewTransition: OrbitMobileOverviewHost {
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
    @ObservationIgnored private var overviewBarViews = NSHashTable<UIView>.weakObjects()
    @ObservationIgnored private var isApplyingPresentation = false
    @ObservationIgnored private var capturedPageTabID: UUID?
    @ObservationIgnored private var dragOpenedAt: ContinuousClock.Instant?
    @ObservationIgnored private var generation = 0
    private(set) var phase: Phase
    private(set) var hiddenTabID: UUID?
    private(set) var pageBarOpacity: Double
    private(set) var overviewBarOpacity: Double
    var canOpen: Bool { !model.selectedSpaceIsLocked && !phase.isOpenOrOpening }
    var isTransitioning: Bool {
        animator?.isRunning == true || phase == .opening || phase == .closing || phase == .interactive
    }
    var showsCards: Bool { phase != .closed }
    var isLeaving: Bool { phase == .closing }
    var isAtRest: Bool { phase == .open && !isTransitioning }
    private var reducesMotion: Bool { UIAccessibility.isReduceMotionEnabled }

    // MARK: - Initializers

    init(model: MobileBrowserRootModel) {
        self.model = model
        let isOpen = Self.showsSwitcher(model.presentation)
        phase = isOpen ? .open : .closed
        pageBarOpacity = isOpen ? 0 : 1
        overviewBarOpacity = isOpen ? 1 : 0
        drag.overview = self
    }

    // MARK: - Actions - Bars

    func registerBarView(_ view: UIView) {
        overviewBarViews.add(view)
        if let animator, animator.isRunning, phase == .opening || phase == .closing {
            let targetAlpha: CGFloat = phase == .opening ? 1 : 0
            view.alpha = targetAlpha == 1 ? 0 : 1
            animator.addAnimations { [weak view] in view?.alpha = targetAlpha }
        } else {
            view.alpha = CGFloat(overviewBarOpacity)
        }
    }

    func unregisterBarView(_ view: UIView) {
        overviewBarViews.remove(view)
    }

    private func setBarAlpha(page: Double, overview: Double) {
        if pageBarOpacity != page { pageBarOpacity = page }
        if overviewBarOpacity != overview { overviewBarOpacity = overview }
        for view in overviewBarViews.allObjects { view.alpha = CGFloat(overview) }
    }

    /// Cancels an active drag or reverts a drag-triggered overview opened right as the app leaves the foreground
    /// (for example, an iPhone home-indicator swipe up that fired `DragGesture.onEnded` just before resigning active).
    func cancelForSceneDeactivation() {
        drag.cancel()
        if phase == .interactive {
            rest(.closed)
            return
        }
        if phase.isOpenOrOpening, let dragOpenedAt, ContinuousClock.now - dragOpenedAt < .seconds(1.2) {
            self.dragOpenedAt = nil
            interrupt()
            isApplyingPresentation = true
            model.send(.close)
            isApplyingPresentation = false
            rest(.closed)
        }
    }

    private static func showsSwitcher(_ presentation: BrowserPresentation) -> Bool {
        guard presentation.stage != .locked else { return false }
        if case .switcher = presentation.layer { return true }
        return false
    }

    // MARK: - Actions - Finger

    func pull(to progress: CGFloat) {
        if phase == .closed, progress > 0 {
            generation += 1
            if let page = model.selectedPage {
                model.tabPictures.capture(page)
                capturedPageTabID = page.tabID
            }
            if model.browser.shownTab?.surface != .webPage { heldPicture = pagePicture() }
            phase = .interactive
            hiddenTabID = model.browser.shownTab?.id
            grid?.applyVisibility()
            hiddenTabID.map { grid?.reveal($0) }
        }
        guard phase == .interactive else { return }
        let pageAlpha = max(0, Double(1 - progress * 2.4))
        let overviewAlpha = model.isWide ? 0 : max(0, Double((progress - 0.35) / 0.65))
        setBarAlpha(page: pageAlpha, overview: overviewAlpha)
        focus?.hold(at: progress * 0.25)
        placeGrid(isBack: true, alpha: progress)
    }

    func letGo() { if phase == .interactive { rest(.closed) } }

    // MARK: - Actions - Opening

    func followPresentation() {
        guard !isApplyingPresentation else { return }
        let isShown = Self.showsSwitcher(model.presentation)
        guard isShown != phase.isOpenOrOpening else { return }
        if isShown {
            animateOpen(from: nil, velocity: .zero)
        } else if model.presentation.stage != .locked, model.presentation.layer == .none {
            animateClose(to: nil, showsCardFlight: true)
        } else {
            interrupt()
            rest(.closed)
        }
    }

    func open(
        side: BrowserPresentation.Side? = nil, from frame: CGRect? = nil, velocity: CGVector = .zero,
        fromDrag: Bool = false
    ) {
        guard canOpen else { return }
        let targetSide = side ?? (model.isOnAgentsStage ? .agents : .tabs)
        dragOpenedAt = fromDrag ? .now : nil
        if !Self.showsSwitcher(model.presentation) {
            isApplyingPresentation = true
            model.send(.openSwitcher(targetSide))
            isApplyingPresentation = false
        }
        guard Self.showsSwitcher(model.presentation) else { return }
        animateOpen(from: frame, velocity: velocity)
    }

    private func animateOpen(from frame: CGRect?, velocity: CGVector) {
        let picture = heldPicture ?? pagePicture()
        let left = interrupt()
        let isHeld = phase == .interactive
        let tab = model.browser.shownTab
        let wasRevealed = isHeld && tab?.id == hiddenTabID
        phase = .opening
        hiddenTabID = tab?.id
        grid?.applyVisibility()
        if !wasRevealed { tab.map { grid?.reveal($0.id) } }
        let place = pageFrame()
        let start = left ?? place.flatMap { place in frame?.offsetBy(dx: place.minX, dy: place.minY) } ?? place
        let target = model.presentation.layer == .switcher(.tabs) ? tab.flatMap { cardFrame(of: $0.id) } : nil
        let radius = frame.flatMap { frame in
            place.map { OrbitMobileTokens.pageCornerRadius * frame.width / $0.width }
        }
        let card =
            (model.presentation.layer == .switcher(.tabs) || frame != nil)
            ? start.flatMap { fly(picture, from: $0, isCard: false, cornerRadius: radius ?? pageCornerRadius) }
            : nil
        card?.closeButton.isHidden = tab?.placement.isDurable != false
        card?.closeButton.alpha = 0
        if !isHeld {
            placeGrid(isBack: true, alpha: 1)
            if left == nil { focus?.hold(at: 0) }
        }
        move(.open, showsOverviewBars: true, velocity: velocity) { [self] in
            placeGrid(isBack: false, alpha: 1)
            focus?.hold(at: 1)
            if let target {
                card?.closeButton.alpha = 1
                card?.land(in: target, isCard: true)
            } else {
                card?.alpha = 0
            }
        }
        if let page = model.selectedPage, capturedPageTabID != page.tabID {
            model.tabPictures.capture(page)
            capturedPageTabID = page.tabID
        }
    }

    /// This grid is made before the tabs come up, so nothing waits for its cards.
    func cardsDidLayOut() {}

    // MARK: - Actions - Closing

    func close(to tabID: UUID? = nil) {
        guard phase.isOpenOrOpening else { return }
        let shownID = model.browser.shownTab?.id
        let wasShowingTabs = model.presentation.layer == .switcher(.tabs)
        let targetID = tabID ?? shownID
        if let tabID, tabID != shownID { model.selectTab(tabID) }
        if Self.showsSwitcher(model.presentation) {
            isApplyingPresentation = true
            model.send(.close)
            isApplyingPresentation = false
        }
        guard model.presentation.stage != .locked, model.presentation.layer == .none else {
            interrupt()
            return rest(.closed)
        }
        animateClose(to: targetID, showsCardFlight: wasShowingTabs)
    }

    private func animateClose(to tabID: UUID?, showsCardFlight: Bool) {
        let shownID = model.browser.shownTab?.id
        let targetID = tabID ?? shownID
        if showsCardFlight { targetID.map { grid?.reveal($0) } }
        let left = interrupt()
        let start =
            showsCardFlight
            ? ((targetID == hiddenTabID ? left : nil) ?? targetID.flatMap(cardFrame(of:)))
            : nil
        let picture = showsCardFlight ? targetID.flatMap(cardPicture(of:)) : nil
        let isClosable = targetID.flatMap { model.browser.shownSpace?.shownTab($0) }?.placement.isDurable == false
        phase = .closing
        hiddenTabID = showsCardFlight ? targetID : nil
        grid?.applyVisibility()
        let place = pageFrame()
        let card = showsCardFlight ? (start ?? place).flatMap { fly(picture, from: $0, isCard: true) } : nil
        card?.closeButton.isHidden = !isClosable
        card?.alpha = start == nil ? 0 : 1
        move(.closed, showsOverviewBars: false) { [self] in
            placeGrid(isBack: true, alpha: 0)
            focus?.hold(at: 0)
            card?.closeButton.alpha = 0
            card?.alpha = 1
            if let place { card?.land(in: place, isCard: false, cornerRadius: pageCornerRadius) }
        }
    }

    // MARK: - Actions - Moving

    private func move(
        _ end: Phase,
        showsOverviewBars: Bool,
        velocity: CGVector = .zero,
        animations: @escaping () -> Void
    ) {
        let started = generation
        let timing: any UITimingCurveProvider =
            reducesMotion
            ? UICubicTimingParameters(animationCurve: .easeOut)
            : UISpringTimingParameters(dampingRatio: 0.9, initialVelocity: velocity)
        let totalDuration = reducesMotion ? Self.duration / 2 : Self.duration
        let animator = UIViewPropertyAnimator(duration: totalDuration, timingParameters: timing)
        let overviewTargetAlpha: CGFloat = showsOverviewBars ? 1 : 0
        let pageTargetOpacity: Double = showsOverviewBars ? 0 : 1
        // Drive card flight, grid transform/alpha, focus blur, and overview bar opacity in one interruptible animator.
        animator.addAnimations(animations)
        animator.addAnimations(
            { [overviewBarViews] in
                for view in overviewBarViews.allObjects { view.alpha = overviewTargetAlpha }
            }, delayFactor: showsOverviewBars ? 0.17 : 0)
        animator.addCompletion { [weak self] _ in
            guard let self, generation == started else { return }
            rest(end)
        }
        let pageFade =
            reducesMotion
            ? Animation.easeOut(duration: totalDuration * 0.5)
            : Animation.easeOut(duration: totalDuration * (showsOverviewBars ? 0.45 : 0.65))
                .delay(showsOverviewBars ? 0 : totalDuration * 0.25)
        withAnimation(pageFade) {
            pageBarOpacity = pageTargetOpacity
            overviewBarOpacity = Double(overviewTargetAlpha)
        }
        self.animator = animator
        animator.startAnimation()
    }

    @discardableResult private func interrupt() -> CGRect? {
        generation += 1
        let isRunning = animator?.isRunning == true
        if isRunning {
            for view in overviewBarViews.allObjects {
                view.alpha = CGFloat(view.layer.presentation()?.opacity ?? Float(view.alpha))
            }
        }
        let frame = isRunning && !reducesMotion ? flying?.layer.presentation()?.frame : nil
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
        if end == .closed { dragOpenedAt = nil }
        flying?.removeFromSuperview()
        flying = nil
        animator = nil
        setBarAlpha(page: end == .open ? 0 : 1, overview: end == .open ? 1 : 0)
        focus?.clear()
        grid?.applyVisibility()
        placeGrid(isBack: false, alpha: 1)
        capturedPageTabID = nil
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
