import SwiftUI
import UIKit

/// The tab overview coming up and going away in a window, as on iOS and iPadOS
/// 27: the page shrinks into its tab's card, or a card grows into its page.
///
/// What flies between the two is the card's own face, drawn by UIKit over both.
/// Whether the window shows the tabs stays the presentation's, which this
/// follows, or tells when a gesture here decides it.
@Observable
@MainActor
final class OrbitMobileOverviewTransition {
    // MARK: - Types

    enum Phase {
        case closed
        /// A finger has the page, with the tabs behind it.
        case interactive
        case opening
        case open
        case closing

        var isOpenOrOpening: Bool { self == .open || self == .opening }
        /// Whether the page is a picture on its way, or gone into its card.
        var hidesPage: Bool { isOpenOrOpening || self == .closing }
    }

    // MARK: - Static Variables

    private static let duration: TimeInterval = 0.36
    /// How far back the tabs stand while the page is in front.
    private static let backScale: CGFloat = 0.93

    // MARK: - Variables

    @ObservationIgnored let drag = OrbitMobilePageDrag()
    @ObservationIgnored weak var grid: OrbitMobileOverviewGridController?
    @ObservationIgnored weak var focus: OrbitMobileOverviewFocus?
    /// Where the page flies, and the page's own place under it.
    @ObservationIgnored weak var hostView: UIView?
    @ObservationIgnored weak var pageView: UIView?
    @ObservationIgnored private unowned let model: MobileBrowserRootModel
    @ObservationIgnored private var animator: UIViewPropertyAnimator?
    @ObservationIgnored private var flying: OrbitMobileCardFace?
    /// The page as it was before a finger took it, for one UIKit can't picture on its own.
    @ObservationIgnored private var heldPicture: Picture?
    /// Counts the ways between the page and the tabs, so one cut short ends nothing.
    @ObservationIgnored private var generation = 0

    private(set) var phase: Phase
    /// The tab whose card is empty while its page is out of it.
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

    /// Brings the tabs up behind a page a finger has taken `progress` of the way.
    func pull(to progress: CGFloat) {
        if phase == .closed, progress > 0 {
            generation += 1
            if model.browser.shownTab?.surface != .webPage { heldPicture = pagePicture() }
            phase = .interactive
            hiddenTabID = model.browser.shownTab?.id
            hiddenTabID.map { grid?.reveal($0) }
        }
        guard phase == .interactive else { return }
        pageBarOpacity = max(0, 1 - progress * 2.4)
        // A wide window's own toolbar is still where the tabs' would be.
        overviewBarOpacity = model.isWide ? 0 : max(0, (progress - 0.35) / 0.65)
        focus?.hold(at: progress * 0.25)
        placeGrid(isBack: true, alpha: progress)
    }

    /// The page is back where it was.
    func letGo() {
        if phase == .interactive { rest(.closed) }
    }

    // MARK: - Actions - Opening

    /// Follows the presentation, which anything else in the window opens and closes the tabs through.
    func followPresentation() {
        let isShown = model.presentation.surface == .overview
        guard isShown != phase.isOpenOrOpening else { return }
        if isShown {
            open()
        } else if case .browsing = model.presentation.surface {
            close()
        } else {
            // Something else covers the page now, and the page is behind it.
            interrupt()
            rest(.closed)
        }
    }

    /// Takes the page into its card, from `frame` of its place where a finger left it there.
    func open(from frame: CGRect? = nil, velocity: CGVector = .zero) {
        guard canOpen else { return }
        let picture = heldPicture ?? pagePicture()
        let left = interrupt()
        let isHeld = phase == .interactive
        let tab = model.browser.shownTab
        phase = .opening
        hiddenTabID = tab?.id
        if model.presentation.surface != .overview { model.send(.showOverview) }
        if let page = model.selectedPage { model.tabPictures.capture(page) }
        tab.map { grid?.reveal($0.id) }
        showBars(ofPage: false)

        let place = pageFrame()
        let start = left ?? place.flatMap { place in frame?.offsetBy(dx: place.minX, dy: place.minY) } ?? place
        let target = tab.flatMap { cardFrame(of: $0.id) }
        // A finger has the page's corners as small as the rest of it.
        let radius = frame.flatMap { frame in
            place.map { OrbitMobileTokens.pageCornerRadius * frame.width / $0.width }
        }
        let card = start.flatMap { fly(picture, from: $0, isCard: false, cornerRadius: radius ?? pageCornerRadius) }
        card?.closeButton.isHidden = tab?.placement.isDurable != false
        card?.closeButton.alpha = 0
        if !isHeld { placeGrid(isBack: true, alpha: 1) }
        focus?.settle(isSharp: true)
        move(.open, velocity: velocity) { [self] in
            placeGrid(isBack: false, alpha: 1)
            if let target {
                card?.closeButton.alpha = 1
                card?.land(in: target, isCard: true)
            } else {
                card?.alpha = 0
            }
        } rested: { [model] in
            // The card's own picture may still be on its way.
            model.tabPictures.pendingTabID == nil ? 0 : 0.15
        }
    }

    // MARK: - Actions - Closing

    /// Grows `tabID`'s card, or the shown tab's, into its page.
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
        // The page starts over now, and is drawn by the time its card is as large.
        if let tabID, tabID != shownID { model.selectTab(tabID) }
        if model.presentation.surface == .overview { model.send(.close) }
        guard case .browsing = model.presentation.surface else { return rest(.closed) }
        showBars(ofPage: true)

        let place = pageFrame()
        let card = (start ?? place).flatMap { fly(picture, from: $0, isCard: true) }
        card?.closeButton.isHidden = !isClosable
        card?.alpha = start == nil ? 0 : 1
        focus?.settle(isSharp: false)
        move(.closed) { [self] in
            placeGrid(isBack: true, alpha: 0)
            card?.closeButton.alpha = 0
            card?.alpha = 1
            if let place { card?.land(in: place, isCard: false, cornerRadius: pageCornerRadius) }
        } rested: {
            // Another tab's page takes a moment to be drawn again.
            targetID == shownID ? 0 : 0.08
        }
    }

    // MARK: - Actions - Moving

    /// Moves to `end`, where the card in flight gives way to what is under it after the delay `rested` answers.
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

    /// Stops whatever is on its way, and answers where it had the page.
    @discardableResult
    private func interrupt() -> CGRect? {
        generation += 1
        let isMoving = animator?.isRunning == true
        let frame = isMoving && !reducesMotion ? flying?.layer.presentation()?.frame : nil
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
        placeGrid(isBack: false, alpha: 1)
    }

    private func showBars(ofPage isPage: Bool) {
        withAnimation(.easeOut(duration: 0.1)) {
            if isPage { overviewBarOpacity = 0 } else { pageBarOpacity = 0 }
        }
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

    /// The corners of the window's own page, which follow the screen's where it has round ones.
    private var pageCornerRadius: CGFloat {
        guard let window = hostView?.window, window.safeAreaInsets.bottom > 0 else { return 0 }
        return model.isWide ? OrbitMobileTokens.wideCornerRadius : OrbitMobileTokens.pageCornerRadius
    }

    private func pageFrame() -> CGRect? {
        guard let hostView, let pageView, pageView.window != nil, pageView.bounds.width > 1 else { return nil }
        return pageView.convert(pageView.bounds, to: hostView)
    }

    /// Where the tab's card is, or nil where reduced motion or no card has the page fade instead.
    private func cardFrame(of tabID: UUID) -> CGRect? {
        guard !reducesMotion, let hostView, let grid, let face = grid.face(of: tabID), let cell = face.superview else {
            return nil
        }
        // The tabs stand further back while the page is in front, and its card is where they will be.
        let transform = grid.collectionView.transform
        grid.collectionView.transform = .identity
        defer { grid.collectionView.transform = transform }
        return cell.convert(face.frame, to: hostView)
    }

    // MARK: - Actions - Pictures

    private struct Picture {
        let view: UIView
        let size: CGSize
        var band: CGFloat = 0
    }

    private func cardPicture(of tabID: UUID) -> Picture? {
        if let image = model.tabPictures[tabID] {
            return Picture(
                view: UIImageView(image: image), size: image.size, band: model.tabPictures.band(of: tabID))
        }
        if tabID == model.browser.shownTab?.id, let page = pagePicture() { return page }
        guard let shown = grid?.face(of: tabID)?.picture, let copy = shown.snapshotView(afterScreenUpdates: false)
        else { return nil }
        return Picture(view: copy, size: shown.bounds.size)
    }

    /// The page as it is now, without the bars over it, or nil where neither it nor the screen can show it.
    private func pagePicture() -> Picture? {
        guard let place = pageFrame(), let hostView, let window = hostView.window else { return nil }
        let view = UIView(frame: CGRect(origin: .zero, size: place.size))
        var shown = CGRect(origin: .zero, size: place.size)
        var band: CGFloat = 0
        let copy: UIView?
        if let page = model.selectedPage, model.browser.shownTab?.surface == .webPage,
            model.presentedSplitMembers.count < 2
        {
            view.backgroundColor = page.underPageColor ?? .systemBackground
            copy = page.webView.snapshotView(afterScreenUpdates: false)
            band = page.webView.obscuredContentInsets.top / place.width
        } else if phase == .closed {
            // The bar along the bottom lies over the page, so what is under it is left out.
            if !model.isWide {
                shown.size.height -= window.safeAreaInsets.bottom + OrbitMobileTokens.iphoneCapsuleHeight + 18
            }
            view.backgroundColor = .systemGroupedBackground
            copy = window.resizableSnapshotView(
                from: CGRect(origin: hostView.convert(place, to: window).origin, size: shown.size),
                afterScreenUpdates: false, withCapInsets: .zero)
        } else {
            copy = nil
        }
        guard let copy else { return nil }
        copy.frame = shown
        copy.autoresizingMask = [.flexibleWidth, .flexibleHeight, .flexibleBottomMargin]
        view.addSubview(copy)
        return Picture(view: view, size: place.size, band: band)
    }
}
