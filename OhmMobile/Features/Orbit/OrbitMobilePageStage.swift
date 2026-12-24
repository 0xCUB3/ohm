import SwiftUI

/// The shown tab's page, filling the window, and the pages either side of it
/// while a drag on the address bar moves them.
///
/// Every page keeps one identity from the moment it slides in, so becoming the
/// shown one changes nothing but where it is.
struct OrbitMobilePageStage: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let tabs: [TabStateModel]
    let drag: OrbitMobilePageDrag
    let overviewTransition: OrbitMobileOverviewTransition
    let isInCard: Bool
    let canAddTab: Bool
    let topBarInset: CGFloat
    let safeArea: EdgeInsets
    let coversBottomSafeArea: Bool
    let bottomInset: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var browser: BrowserStore { model.browser }

    // MARK: - Body

    var body: some View {
        ZStack {
            ForEach(drag.slots(shown: browser.shownTab, neighbor: neighbor, canAdd: canAddTab)) { slot in
                page(in: slot)
                    .modifier(
                        OrbitMobileDraggedPage(
                            drag: drag, side: slot.side, isNew: slot.isNew,
                            isClosable: slot.tab?.placement.isDurable == false)
                    )
                    .animation(OrbitMobileTokens.contentMotion) {
                        $0.opacity(slot.side != 0 && (isInCard || drag.showsTabs) ? 0 : 1)
                    }
                    .zIndex(slot.isNew ? -1 : 0)
                    .transition(.identity)
            }
        }
        .onGeometryChange(for: CGSize.self) {
            $0.size
        } action: {
            drag.window = $0
        }
        .onChange(of: isInCard) { _, isInCard in if !isInCard { drag.rest() } }
        .gesture(OrbitMobilePagePinch(page: model.selectedPage, moved: drag.pinch, ended: endPinch))
    }

    private func endPinch(speed: CGFloat) {
        let lift = drag.pinchLift(of: speed)
        let currentFrame = drag.drawnPageFrame()
        let willOpen =
            drag.phase == .pinched && (drag.place.lift - lift * 0.25 > drag.window.height / 6 || speed < -0.5)
        if willOpen && !model.selectedSpaceIsLocked {
            let velocity = CGVector(dx: 0, dy: min(2.0, max(-2.0, -lift / max(1, drag.window.height))))
            let snapshot = overviewTransition.captureStageSnapshot(model: model)
            drag.finishIntoOverview()
            overviewTransition.open(
                model: model,
                startFrame: currentFrame.isEmpty ? nil : currentFrame,
                startCornerRadius: OrbitMobileTokens.pageCornerRadius,
                initialVelocity: velocity,
                fromSnapshot: snapshot)
            return
        }
        drag.end(
            velocity: CGSize(width: 0, height: lift),
            shown: browser.shownTab, isAdding: false,
            animation: reduceMotion ? OrbitMobileTokens.contentMotion : OrbitMobileTokens.pageMotion,
            show: { _ in false },
            showTabs: { overviewTransition.open(model: model) },
            rested: { overviewTransition.cancelInteractive() })
    }

    // MARK: - Actions - Pages

    private func page(in slot: OrbitMobilePageDrag.Slot) -> some View {
        let isShown = slot.side == 0
        let isLocked = model.selectedSpaceIsLocked
        // A tab on the Start Page or in Ask may have a page in memory that shows
        // nothing, and lays out as if it had none.
        let page: MobileBrowserPage? =
            isLocked || slot.tab?.surface != .webPage
            ? nil : isShown ? model.selectedPage : slot.tab.flatMap { model.pages.swipePreviewPage(for: $0.id) }
        let isAsk = slot.tab?.nativeView == .ask && model.presentation.conversation != nil
        // A page back on screen takes WebKit a moment to draw again, and one
        // that isn't in memory has yet to load, so a picture stands in for it.
        let hasPicture = slot.tab.map { model.tabPictures[$0.id] != nil } == true
        let isBlank = (page?.committedNavigationCount ?? 0) == 0 && page?.live.failure == nil
        let isWeb = slot.tab?.surface == .webPage && !isLocked && slot.id != drag.outgoingID
        // A page waits behind its picture until nothing moves, since bringing it in takes more than a frame.
        let isPictured =
            isWeb
            && (model.tabPictures.landingTabID == slot.id || hasPicture && (!isShown || drag.outgoingID != nil))
        let awaitsPage = isPictured || isWeb && isBlank && (hasPicture || !isShown)

        return ZStack {
            color(of: page, in: slot.tab).ignoresSafeArea()

            if !isPictured, isShown || page != nil || slot.tab?.surface != .webPage {
                OrbitMobilePageCardView(
                    model: model,
                    tab: slot.tab,
                    page: page,
                    bottomOverlayInset: bottomInset,
                    systemSafeAreaTop: safeArea.top + topBarInset,
                    systemSafeAreaBottom: coversBottomSafeArea ? safeArea.bottom : 0
                )
                // The stage reaches the window's edges. A page takes what covers
                // its top as an inset of its own, and everything else stays clear.
                .padding(.top, page == nil ? safeArea.top + topBarInset : 0)
                .padding(.leading, safeArea.leading)
                .padding(.trailing, safeArea.trailing)
                .ignoresSafeArea(isAsk ? .container : .all, edges: .bottom)
                .transition(.identity)
            }

            if awaitsPage, let tab = slot.tab {
                // The page comes in under its picture, which stays until WebKit has drawn it.
                placeholder(for: tab)
                    .zIndex(1)
                    .transition(
                        .asymmetric(
                            insertion: .identity,
                            removal: .opacity.animation(OrbitMobileTokens.contentMotion.delay(0.3))))
            }
        }
        .animation(OrbitMobileTokens.contentMotion, value: awaitsPage)
    }

    private func placeholder(for tab: TabStateModel) -> some View {
        Color(uiColor: .systemBackground)
            .overlay(alignment: .top) {
                if let picture = model.tabPictures[tab.id] {
                    Image(uiImage: picture).resizable().scaledToFit()
                } else {
                    OrbitMobileTabFavicon(
                        tab: tab, favicons: browser.core.state.favicons, size: 44, cornerRadius: 10
                    )
                    .frame(maxHeight: .infinity)
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// The page's own color, which reaches past the safe areas around it.
    private func color(of page: MobileBrowserPage?, in tab: TabStateModel?) -> Color {
        guard let page else {
            let isEmpty = tab.map(OrbitMobileTokens.isStartSurface) ?? true
            return Color(uiColor: isEmpty ? .systemGroupedBackground : .systemBackground)
        }
        return Color(uiColor: page.underPageColor ?? .systemBackground)
    }

    private func neighbor(_ direction: Int) -> TabStateModel? {
        OrbitMobilePageDrag.neighbor(direction, of: browser.shownTab, in: tabs)
    }
}

/// Moves one page with the drag. It alone reads where the finger is, so the
/// page inside isn't made again for every point of it.
private struct OrbitMobileDraggedPage: ViewModifier {
    let drag: OrbitMobilePageDrag
    let side: CGFloat
    let isNew: Bool
    let isClosable: Bool

    @Environment(\.pageLanded) private var landed
    @Environment(\.pageCardWidth) private var cardWidth

    func body(content: Content) -> some View {
        let position = side + drag.place.travel
        content
            // The page is over its card, so it brings the card's cross along.
            .overlay {
                if side == 0, isClosable, landed > 0, let cardWidth {
                    GeometryReader { proxy in
                        OrbitMobileCloseMark()
                            .scaleEffect(
                                1 / (1 + (cardWidth / max(1, proxy.size.width) - 1) * landed), anchor: .topTrailing
                            )
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .ignoresSafeArea()
                    .opacity(Double(landed))
                }
            }
            .clipShape(.rect(cornerRadius: drag.isMoving ? OrbitMobileTokens.pageCornerRadius : 0, style: .continuous))
            // Its own animation, since the page's way into its card, which is
            // around this, would leave it with none.
            .animation(drag.settling) {
                $0.modifier(
                    OrbitMobilePagePlacement(
                        position: position, lift: drag.place.lift, isNew: isNew, landed: landed,
                        drawn: side == 0 ? drag.drawn : nil
                    )
                    .ignoredByLayout()
                )
                .blur(radius: isNew ? OrbitMobileTokens.revealBlur * abs(position) : 0)
                .opacity(isNew ? 1 - abs(position) : 1)
            }
    }
}

/// Two fingers closing on a page that is as small as it goes, which brings up
/// the tab overview. Any other pinch is the page's own, to zoom with.
struct OrbitMobilePagePinch: UIGestureRecognizerRepresentable {
    // MARK: - Variables

    let page: MobileBrowserPage?
    let moved: (_ scale: CGFloat) -> Void
    let ended: (_ speed: CGFloat) -> Void

    // MARK: - Actions

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPinchGestureRecognizer {
        let recognizer = UIPinchGestureRecognizer()
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPinchGestureRecognizer, context: Context) {
        context.coordinator.scrollView = page?.webView.scrollView
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPinchGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began, .changed: moved(recognizer.scale)
        case .ended: ended(recognizer.velocity)
        case .cancelled, .failed: ended(0)
        default: break
        }
    }

    // MARK: - Types

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        weak var scrollView: UIScrollView?

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pinch = gestureRecognizer as? UIPinchGestureRecognizer, pinch.scale < 1 else { return false }
            return scrollView.map { $0.zoomScale <= $0.minimumZoomScale + 0.01 } ?? true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            otherGestureRecognizer is UIPinchGestureRecognizer
        }
    }
}
