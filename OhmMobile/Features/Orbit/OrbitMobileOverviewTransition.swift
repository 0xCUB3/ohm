import Observation
import SwiftUI
import UIKit

/// Single state enum for the tab overview presentation and gesture lifecycle.
enum OrbitMobileOverviewPhase: Equatable {
    case closed
    case interactive
    case opening
    case open
    case closing

    var showsOverviewSurface: Bool { self != .closed }
    var isOpenOrOpening: Bool { self == .open || self == .opening }
    var isInteractiveOrOpen: Bool { self == .open || self == .interactive }
}

/// Hardware-accelerated UIKit transition coordinator for opening and closing the
/// tab overview, matching Safari on iOS and iPadOS 27.
///
/// Drives a real flying snapshot view with continuous corner-radius morphing,
/// top-anchored aspect-fill un/cropping (zero stretch), a `UIVisualEffectView`
/// blur backdrop animated via `UIViewPropertyAnimator`, and synchronized bar
/// cross-fades — all without SwiftUI software blur over 60 cards.
@Observable
@MainActor
final class OrbitMobileOverviewTransition {
    // MARK: - Static Variables

    private static let cardCornerRadius = OrbitMobileTokens.cardCornerRadius
    private static let openSpringDamping: CGFloat = 0.89
    private static let closeSpringDamping: CGFloat = 0.90
    private static let transitionDuration: TimeInterval = 0.36
    private static let reduceMotionDuration: TimeInterval = 0.18
    private static let overviewBackScale: CGFloat = 0.93

    // MARK: - Variables

    private(set) var phase: OrbitMobileOverviewPhase = .closed
    /// Opacity of the browsing address bar during transitions.
    private(set) var browseBarOpacity: CGFloat = 1
    /// Opacity of the overview top/bottom bars during transitions.
    private(set) var overviewBarOpacity: CGFloat = 0

    @ObservationIgnored weak var overviewController: OrbitMobileTabOverviewController?
    @ObservationIgnored weak var overviewRootView: UIView?
    @ObservationIgnored weak var blurView: UIVisualEffectView?
    @ObservationIgnored weak var hostView: UIView?
    @ObservationIgnored weak var pageStageView: UIView?

    @ObservationIgnored private var activeAnimator: UIViewPropertyAnimator?
    @ObservationIgnored private var blurAnimator: UIViewPropertyAnimator?
    @ObservationIgnored private var flyingContainer: UIView?
    @ObservationIgnored private var generation = 0

    // MARK: - Actions - Interactive Drag Updates

    /// Called while a finger pulls up or pinches the live page before letting go.
    func updateInteractive(progress: CGFloat) {
        guard phase != .opening && phase != .closing else { return }
        let clamped = min(1, max(0, progress))
        if clamped > 0 {
            if phase == .closed {
                phase = .interactive
                prepareOverviewBackdropForInteractive()
            }
            chromeProgressSet(browse: max(0, 1 - clamped * 2.4), overview: max(0, (clamped - 0.35) / 0.65))
            applyBackdropState(
                blurAmount: 1 - clamped * 0.25, scale: Self.overviewBackScale + 0.03 * clamped, alpha: clamped)
        } else if phase == .interactive {
            cancelInteractive()
        }
    }

    func cancelInteractive() {
        guard phase == .interactive else { return }
        phase = .closed
        chromeProgressSet(browse: 1, overview: 0)
        clearBlurAnimator()
        overviewRootView?.transform = .identity
        overviewRootView?.alpha = 0
        overviewRootView?.isHidden = true
        overviewController?.setTransitionHiddenTab(nil)
    }

    // MARK: - Actions - Open

    /// Opens the tab overview with a Safari-matched page-to-card zoom animation.
    /// When `startFrame` is provided (from a swipe-up or pinch release), the
    /// flying page continues smoothly from that exact rect and finger velocity.
    func open(
        model: MobileBrowserRootModel,
        startFrame: CGRect? = nil,
        startCornerRadius: CGFloat? = nil,
        initialVelocity: CGVector = .zero,
        fromSnapshot: UIView? = nil,
        completion: (() -> Void)? = nil
    ) {
        let targetTab = model.browser.shownTab
        let targetTabID = targetTab?.id
        let isLocked = model.selectedSpaceIsLocked
        let reduceMotion = UIAccessibility.isReduceMotionEnabled

        cancelActiveAnimations()
        generation &+= 1
        let myGen = generation
        phase = .opening

        // Tell presentation immediately so state stays owned by the core/presentation.
        if model.presentation.surface != .overview {
            model.send(.showOverview)
        }

        // Capture a pixel-exact snapshot of the live page right now (<1ms GPU copy).
        let liveSnapshot = fromSnapshot ?? captureStageSnapshot(model: model)

        // Ensure the target card is scrolled into view and laid out *before* querying its frame.
        if let overviewController, !isLocked {
            overviewController.prepareForTransition(to: targetTabID)
        }

        guard !reduceMotion, let hostView, let targetTabID, !isLocked,
            let targetFrame = overviewController?.cardFrameInWindow(for: targetTabID),
            let hostBounds = hostWindowBounds(),
            let targetInHost = convertFromWindow(targetFrame, to: hostView),
            let snapshotView = liveSnapshot
        else {
            // Reduced motion, locked Space, or no target card: clean fade-in.
            finishImmediateOpen(model: model, completion: completion)
            return
        }

        let startRect = startFrame.flatMap { convertFromWindow($0, to: hostView) } ?? hostBounds
        let beginRadius =
            startCornerRadius
            ?? (startFrame == nil ? displayCornerRadius(for: hostView) : OrbitMobileTokens.pageCornerRadius)

        // Build flying card wrapper matching Safari's clipped corner curve and shadow.
        let flying = makeFlyingCard(
            content: snapshotView,
            initialFrame: startRect,
            initialCornerRadius: beginRadius,
            showsCloseMark: targetTab?.placement.isDurable == false,
            closeInitialAlpha: 0,
            containerSize: hostBounds.size)
        hostView.addSubview(flying.wrapper)
        flyingContainer = flying.wrapper

        overviewController?.setTransitionHiddenTab(targetTabID)
        overviewRootView?.isHidden = false
        overviewRootView?.alpha = 1
        applyBackdropState(blurAmount: 0.95, scale: Self.overviewBackScale, alpha: 1)

        // Capture a persistent crisp snapshot asynchronously while the card settles.
        if let page = model.selectedPage, !isLocked {
            model.tabPictures.capture(page)
        }

        let timing = UISpringTimingParameters(
            dampingRatio: Self.openSpringDamping, initialVelocity: initialVelocity)
        let animator = UIViewPropertyAnimator(duration: Self.transitionDuration, timingParameters: timing)

        let closeView = flying.closeMark
        let clipView = flying.clipView
        let contentView = flying.contentView
        let fullSize = hostBounds.size

        // Match live scale at frame 0 so swipe-up releases never crop/jump for a frame.
        let startScale = fullSize.width > 0 ? startRect.width / fullSize.width : 1
        contentView.frame = CGRect(x: 0, y: 0, width: startRect.width, height: fullSize.height * startScale)

        // Configure blur ramp from blurred -> crisp using UIViewPropertyAnimator for locked 60fps.
        setupBlurAnimator(from: 1.0, to: 0.0, duration: Self.transitionDuration * 0.92, timing: timing)

        animator.addAnimations { [weak self] in
            guard let self else { return }
            flying.wrapper.frame = targetInHost
            clipView.frame = CGRect(origin: .zero, size: targetInHost.size)
            flying.wrapper.layer.shadowPath =
                UIBezierPath(
                    roundedRect: CGRect(origin: .zero, size: targetInHost.size),
                    cornerRadius: Self.cardCornerRadius
                ).cgPath
            clipView.layer.cornerRadius = Self.cardCornerRadius
            flying.wrapper.layer.cornerRadius = Self.cardCornerRadius
            flying.wrapper.layer.shadowOpacity = self.isDarkMode ? 0.36 : 0.14
            flying.wrapper.layer.shadowRadius = 10
            flying.wrapper.layer.shadowOffset = CGSize(width: 0, height: 4)

            // Top-anchored aspect-fill: scale width smoothly to card width, let bottom crop naturally.
            let scale = fullSize.width > 0 ? targetInHost.width / fullSize.width : 1
            contentView.frame = CGRect(x: 0, y: 0, width: targetInHost.width, height: fullSize.height * scale)

            self.overviewRootView?.transform = .identity
        }
        withAnimation(.easeOut(duration: 0.10)) {
            browseBarOpacity = 0
        }
        withAnimation(.easeOut(duration: 0.20).delay(0.06)) {
            overviewBarOpacity = 1
        }
        if let closeView {
            UIView.animate(withDuration: 0.22, delay: 0.08, options: [.curveEaseOut]) {
                closeView.alpha = 1
            }
        }
        animator.addCompletion { [weak self] _ in
            guard let self, self.generation == myGen else { return }
            let finishReveal = { [weak self] in
                guard let self, self.generation == myGen else { return }
                self.overviewController?.setTransitionHiddenTab(nil)
                self.flyingContainer?.removeFromSuperview()
                self.flyingContainer = nil
                self.clearBlurAnimator()
                self.overviewRootView?.transform = .identity
                self.phase = .open
                self.chromeProgressSet(browse: 0, overview: 1)
                completion?()
            }
            // Wait briefly if the persistent snapshot hasn't landed yet so the
            // card never flashes blank between the flying snapshot and the cell.
            if model.tabPictures.pendingTabID == targetTabID && !model.tabPictures.hasPicture(for: targetTabID) {
                self.clearBlurAnimator()
                self.overviewRootView?.transform = .identity
                self.phase = .open
                self.chromeProgressSet(browse: 0, overview: 1)
                Task { @MainActor in
                    for _ in 0..<8 {
                        if model.tabPictures.hasPicture(for: targetTabID) { break }
                        try? await Task.sleep(for: .milliseconds(25))
                    }
                    finishReveal()
                }
            } else {
                finishReveal()
            }
        }

        activeAnimator = animator
        animator.startAnimation()
        blurAnimator?.startAnimation()
    }

    // MARK: - Actions - Close

    /// Closes the overview by expanding `tabID`'s card directly into the full page.
    func close(
        to tabID: UUID?,
        model: MobileBrowserRootModel,
        sendClose: Bool = true,
        completion: (() -> Void)? = nil
    ) {
        let currentShownID = model.browser.shownTab?.id
        let isSwitchingTab = tabID != nil && tabID != currentShownID
        let targetTabID = tabID ?? currentShownID
        let isLocked = model.selectedSpaceIsLocked
        let reduceMotion = UIAccessibility.isReduceMotionEnabled

        cancelActiveAnimations()
        generation &+= 1
        let myGen = generation
        phase = .closing

        // Find card geometry BEFORE closing overview state.
        var cardFrameInHost: CGRect?
        var cardImage: UIImage?
        var cardShowsClose = false
        if !reduceMotion, let targetTabID, !isLocked, let hostView, let overviewController {
            overviewController.prepareForTransition(to: targetTabID)
            if let windowRect = overviewController.cardFrameInWindow(for: targetTabID) {
                cardFrameInHost = convertFromWindow(windowRect, to: hostView)
            }
            cardImage = model.tabPictures.loadPicture(for: targetTabID)
            if let space = model.browser.shownSpace, let tab = space.shownTab(targetTabID) {
                cardShowsClose = !tab.placement.isDurable
            }
        }

        // Capture live snapshot if returning to the same tab and no card picture is ready.
        let fallbackSnapshot: UIView? = {
            guard !isSwitchingTab else { return nil }
            return cardImage == nil ? captureStageSnapshot(model: model) : nil
        }()

        let startContent: UIView? = {
            if let cardImage {
                let imageView = UIImageView(image: cardImage)
                imageView.contentMode = .scaleToFill
                imageView.backgroundColor = .systemBackground
                return imageView
            }
            if let fallbackSnapshot { return fallbackSnapshot }
            if let targetTabID { return overviewController?.snapshotCardFace(for: targetTabID) }
            return nil
        }()

        // Tell the model/core to select the tab and close overview immediately so
        // WebKit warms the real page behind our flying card.
        if let tabID, isSwitchingTab {
            model.selectTab(tabID)
        }
        if sendClose {
            model.send(.close)
        }

        guard !reduceMotion, let hostView, let hostBounds = hostWindowBounds(),
            let startRect = cardFrameInHost, let content = startContent, let targetTabID
        else {
            finishImmediateClose(completion: completion)
            return
        }

        let endRadius = displayCornerRadius(for: hostView)
        let flying = makeFlyingCard(
            content: content,
            initialFrame: startRect,
            initialCornerRadius: Self.cardCornerRadius,
            showsCloseMark: cardShowsClose,
            closeInitialAlpha: 1,
            containerSize: hostBounds.size)

        // Match top-anchored aspect-fill geometry right at frame 0 so there is zero jump.
        if let imageView = content as? UIImageView, let imgSize = imageView.image?.size,
            imgSize.width > 0, imgSize.height > 0
        {
            let imgAspect = imgSize.width / imgSize.height
            let targetHeight = startRect.width / imgAspect
            imageView.frame = CGRect(x: 0, y: 0, width: startRect.width, height: max(startRect.height, targetHeight))
        } else {
            let scale = hostBounds.width > 0 ? startRect.width / hostBounds.width : 1
            content.frame = CGRect(x: 0, y: 0, width: startRect.width, height: hostBounds.height * scale)
        }

        hostView.addSubview(flying.wrapper)
        flyingContainer = flying.wrapper
        overviewController?.setTransitionHiddenTab(targetTabID)
        overviewRootView?.isHidden = false
        overviewRootView?.alpha = 1
        overviewRootView?.transform = .identity

        let timing = UISpringTimingParameters(dampingRatio: Self.closeSpringDamping)
        let animator = UIViewPropertyAnimator(duration: Self.transitionDuration, timingParameters: timing)
        setupBlurAnimator(from: 0.0, to: 1.0, duration: Self.transitionDuration, timing: timing)

        let closeView = flying.closeMark
        let clipView = flying.clipView

        animator.addAnimations { [weak self] in
            guard let self else { return }
            flying.wrapper.frame = hostBounds
            clipView.frame = CGRect(origin: .zero, size: hostBounds.size)
            flying.wrapper.layer.shadowPath =
                UIBezierPath(
                    roundedRect: CGRect(origin: .zero, size: hostBounds.size),
                    cornerRadius: endRadius
                ).cgPath
            clipView.layer.cornerRadius = endRadius
            flying.wrapper.layer.cornerRadius = endRadius
            flying.wrapper.layer.shadowOpacity = 0.22
            flying.wrapper.layer.shadowRadius = 20

            content.frame = CGRect(origin: .zero, size: hostBounds.size)

            self.overviewRootView?.transform = CGAffineTransform(
                scaleX: Self.overviewBackScale, y: Self.overviewBackScale)
            self.overviewRootView?.alpha = 0
        }
        withAnimation(.easeOut(duration: 0.10)) {
            overviewBarOpacity = 0
        }
        withAnimation(.easeOut(duration: 0.18).delay(0.14)) {
            browseBarOpacity = 1
        }
        if let closeView {
            UIView.animate(withDuration: 0.12, delay: 0, options: [.curveEaseOut]) {
                closeView.alpha = 0
            }
        }
        // Keep the flying card opaque over the newly revealed live page until it paints,
        // preventing any flash or jump even on cold tabs.
        animator.addCompletion { [weak self] _ in
            guard let self, self.generation == myGen else { return }
            let wrapper = self.flyingContainer
            self.overviewController?.setTransitionHiddenTab(nil)
            self.clearBlurAnimator()
            self.overviewRootView?.transform = .identity
            self.overviewRootView?.alpha = 0
            self.overviewRootView?.isHidden = true
            self.phase = .closed
            self.chromeProgressSet(browse: 1, overview: 0)

            if let wrapper {
                let fadeDelay: TimeInterval = isSwitchingTab ? 0.08 : 0.0
                let fadeDuration: TimeInterval = isSwitchingTab ? 0.14 : 0.06
                UIView.animate(withDuration: fadeDuration, delay: fadeDelay, options: [.curveEaseOut]) {
                    wrapper.alpha = 0
                } completion: { _ in
                    wrapper.removeFromSuperview()
                    if self.flyingContainer === wrapper { self.flyingContainer = nil }
                    completion?()
                }
            } else {
                completion?()
            }
        }

        activeAnimator = animator
        animator.startAnimation()
        blurAnimator?.startAnimation()
    }

    // MARK: - Actions - Helpers

    /// Immediately dismisses the overview without touching `BrowserPresentation`,
    /// used when another surface (such as address search or Ask) replaces it.
    func dismissImmediately() {
        cancelActiveAnimations()
        generation &+= 1
        overviewController?.setTransitionHiddenTab(nil)
        overviewRootView?.transform = .identity
        overviewRootView?.alpha = 0
        overviewRootView?.isHidden = true
        phase = .closed
        chromeProgressSet(browse: 1, overview: 0)
    }

    private func chromeProgressSet(browse: CGFloat, overview: CGFloat) {
        browseBarOpacity = browse
        overviewBarOpacity = overview
    }

    private func finishImmediateOpen(model: MobileBrowserRootModel, completion: (() -> Void)?) {
        overviewRootView?.isHidden = false
        overviewRootView?.transform = .identity
        overviewRootView?.alpha = 0
        clearBlurAnimator()
        withAnimation(.easeOut(duration: Self.reduceMotionDuration)) {
            chromeProgressSet(browse: 0, overview: 1)
        }
        UIView.animate(withDuration: Self.reduceMotionDuration, delay: 0, options: [.curveEaseOut]) {
            self.overviewRootView?.alpha = 1
        } completion: { _ in
            self.phase = .open
            self.chromeProgressSet(browse: 0, overview: 1)
            if let page = model.selectedPage, !model.selectedSpaceIsLocked {
                model.tabPictures.capture(page)
            }
            completion?()
        }
    }

    private func finishImmediateClose(completion: (() -> Void)?) {
        clearBlurAnimator()
        withAnimation(.easeOut(duration: Self.reduceMotionDuration)) {
            chromeProgressSet(browse: 1, overview: 0)
        }
        UIView.animate(withDuration: Self.reduceMotionDuration, delay: 0, options: [.curveEaseOut]) {
            self.overviewRootView?.alpha = 0
        } completion: { _ in
            self.overviewRootView?.transform = .identity
            self.overviewRootView?.isHidden = true
            self.phase = .closed
            self.chromeProgressSet(browse: 1, overview: 0)
            completion?()
        }
    }

    private func cancelActiveAnimations() {
        activeAnimator?.stopAnimation(true)
        activeAnimator = nil
        clearBlurAnimator()
        flyingContainer?.removeFromSuperview()
        flyingContainer = nil
    }

    private func prepareOverviewBackdropForInteractive() {
        overviewRootView?.isHidden = false
        overviewRootView?.alpha = 0
        overviewRootView?.transform = CGAffineTransform(
            scaleX: Self.overviewBackScale, y: Self.overviewBackScale)
    }

    private func applyBackdropState(blurAmount: CGFloat, scale: CGFloat, alpha: CGFloat) {
        overviewRootView?.alpha = alpha
        overviewRootView?.transform = CGAffineTransform(scaleX: scale, y: scale)
        if let blurView {
            blurView.isHidden = blurAmount <= 0.01
            blurView.alpha = min(1, max(0, blurAmount))
            blurView.effect = UIBlurEffect(style: isDarkMode ? .systemChromeMaterialDark : .systemChromeMaterialLight)
        }
    }

    private func setupBlurAnimator(
        from startAlpha: CGFloat,
        to endAlpha: CGFloat,
        duration: TimeInterval,
        timing: UITimingCurveProvider
    ) {
        clearBlurAnimator()
        guard let blurView else { return }
        blurView.isHidden = false
        if startAlpha >= endAlpha {
            // Opening: start heavily blurred, animate cleanly to no blur.
            blurView.effect = UIBlurEffect(style: isDarkMode ? .systemChromeMaterialDark : .systemChromeMaterialLight)
            blurView.alpha = 1
            let anim = UIViewPropertyAnimator(duration: duration, timingParameters: timing)
            anim.addAnimations {
                blurView.effect = nil
                blurView.alpha = 0
            }
            blurAnimator = anim
        } else {
            // Closing: start crisp, animate smoothly into heavy blur.
            blurView.effect = nil
            blurView.alpha = 1
            let anim = UIViewPropertyAnimator(duration: duration, timingParameters: timing)
            anim.addAnimations {
                blurView.effect = UIBlurEffect(
                    style: self.isDarkMode ? .systemChromeMaterialDark : .systemChromeMaterialLight)
                blurView.alpha = 1
            }
            blurAnimator = anim
        }
    }

    private func clearBlurAnimator() {
        blurAnimator?.stopAnimation(true)
        blurAnimator = nil
        blurView?.effect = nil
        blurView?.alpha = 0
        blurView?.isHidden = true
    }

    /// Captures the live page itself (never an empty anchor view).
    /// Uses the WKWebView's <1ms GPU snapshot for web pages and a clean card/window
    /// snapshot fallback for native tabs (Start Page / Ask / Settings).
    func captureStageSnapshot(model: MobileBrowserRootModel) -> UIView? {
        if let page = model.selectedPage, !model.selectedSpaceIsLocked,
            model.browser.shownTab?.surface == .webPage,
            page.webView.window != nil, page.webView.bounds.width > 1, page.webView.bounds.height > 1
        {
            if let webSnap = page.webView.snapshotView(afterScreenUpdates: false) {
                let container = UIView(frame: webSnap.bounds)
                container.backgroundColor = page.underPageColor ?? .systemBackground
                webSnap.frame = container.bounds
                webSnap.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                container.addSubview(webSnap)
                return container
            }
        }
        // Fallback for non-web pages or cached pictures.
        if let tabID = model.browser.shownTab?.id, let cached = model.tabPictures[tabID] {
            let imageView = UIImageView(image: cached)
            imageView.contentMode = .scaleAspectFill
            imageView.clipsToBounds = true
            imageView.backgroundColor = .systemBackground
            return imageView
        }
        if let window = hostView?.window, window.bounds.width > 1, window.bounds.height > 1 {
            // Crop away the floating bottom bar so it never gets baked into the shrinking card.
            let cropHeight = max(100, window.bounds.height - (UIDevice.current.userInterfaceIdiom == .pad ? 0 : 96))
            let crop = CGRect(x: 0, y: 0, width: window.bounds.width, height: cropHeight)
            return window.resizableSnapshotView(from: crop, afterScreenUpdates: false, withCapInsets: .zero)
        }
        return nil
    }

    private func hostWindowBounds() -> CGRect? {
        guard let hostView, hostView.bounds.width > 1, hostView.bounds.height > 1 else { return nil }
        return hostView.bounds
    }

    private func convertFromWindow(_ rect: CGRect, to view: UIView) -> CGRect? {
        guard let window = view.window else { return nil }
        return window.convert(rect, to: view)
    }

    private func displayCornerRadius(for view: UIView) -> CGFloat {
        if UIDevice.current.userInterfaceIdiom == .pad {
            return 18
        }
        return view.safeAreaInsets.bottom > 0 ? OrbitMobileTokens.pageCornerRadius : 0
    }

    private var isDarkMode: Bool {
        (hostView?.traitCollection.userInterfaceStyle ?? .light) == .dark
    }

    private struct FlyingCard {
        let wrapper: UIView
        let clipView: UIView
        let contentView: UIView
        let closeMark: UIView?
    }

    private func makeFlyingCard(
        content: UIView,
        initialFrame: CGRect,
        initialCornerRadius: CGFloat,
        showsCloseMark: Bool,
        closeInitialAlpha: CGFloat,
        containerSize: CGSize
    ) -> FlyingCard {
        let wrapper = UIView(frame: initialFrame)
        wrapper.backgroundColor = .clear
        wrapper.layer.cornerRadius = initialCornerRadius
        wrapper.layer.cornerCurve = .continuous
        wrapper.layer.shadowColor = UIColor.black.cgColor
        wrapper.layer.shadowOpacity = isDarkMode ? 0.36 : 0.16
        wrapper.layer.shadowRadius = 18
        wrapper.layer.shadowOffset = CGSize(width: 0, height: 6)
        wrapper.layer.shadowPath =
            UIBezierPath(
                roundedRect: CGRect(origin: .zero, size: initialFrame.size), cornerRadius: initialCornerRadius
            ).cgPath

        let clipView = UIView(frame: CGRect(origin: .zero, size: initialFrame.size))
        clipView.backgroundColor = .secondarySystemGroupedBackground
        clipView.clipsToBounds = true
        clipView.layer.cornerRadius = initialCornerRadius
        clipView.layer.cornerCurve = .continuous
        wrapper.addSubview(clipView)

        content.frame = CGRect(origin: .zero, size: containerSize)
        content.autoresizingMask = []
        clipView.addSubview(content)

        var closeMark: UIView?
        if showsCloseMark {
            let badge = UIView(frame: CGRect(x: initialFrame.width - 30, y: 6, width: 24, height: 24))
            badge.autoresizingMask = [.flexibleLeftMargin, .flexibleBottomMargin]
            badge.backgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(0.86)
            badge.layer.cornerRadius = 12
            let icon = UIImageView(
                image: UIImage(
                    systemName: "xmark",
                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 10.5, weight: .bold)))
            icon.tintColor = UIColor.label.withAlphaComponent(0.75)
            icon.contentMode = .scaleAspectFit
            icon.frame = CGRect(x: 6, y: 6, width: 12, height: 12)
            badge.addSubview(icon)
            badge.alpha = closeInitialAlpha
            wrapper.addSubview(badge)
            closeMark = badge
        }

        return FlyingCard(wrapper: wrapper, clipView: clipView, contentView: content, closeMark: closeMark)
    }
}
