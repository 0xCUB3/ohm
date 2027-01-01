import SwiftUI

/// A tab's page in the window or beside it, or its picture until the page has painted.
struct OrbitMobileStagePage: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let tab: TabStateModel?
    let isShown: Bool
    /// Whether the window just left it for the one that is arriving.
    let isLeaving: Bool
    let isArriving: Bool
    let topInset: CGFloat
    let safeArea: EdgeInsets
    let bottomInset: CGFloat
    /// Whether the keyboard took the bar's place. Ohm's own surfaces lay out
    /// above it; WebKit fits a web page to it, so a page's insets stay put.
    let yieldsBottomToKeyboard: Bool

    @Environment(\.orbitPageIsCovered) private var isCovered

    private var browser: BrowserStore { model.browser }

    // MARK: - Body

    var body: some View {
        let isLocked = model.selectedSpaceIsLocked
        let page: MobileBrowserPage? =
            isLocked || tab?.surface != .webPage
            ? nil : isShown ? model.selectedPage : tab.flatMap { model.pages.swipePreviewPage(for: $0.id) }
        let hasPicture = tab.map { model.tabPictures[$0.id] != nil } == true
        let yieldsBottom = page == nil && yieldsBottomToKeyboard
        let isBlank = (page?.committedNavigationCount ?? 0) == 0 && page?.live.failure == nil
        let hasPaintedPage = page != nil && !isBlank
        let isWeb = tab?.surface == .webPage && !isLocked && !isLeaving
        let isPictured = isWeb && hasPicture && (!isShown || isArriving)
        let awaitsPage = isPictured || isWeb && isBlank && (hasPicture || !isShown)

        return ZStack {
            color(of: page, in: tab).ignoresSafeArea()
            if !isPictured || hasPaintedPage, isShown || page != nil || tab?.surface != .webPage {
                OrbitMobilePageCardView(
                    model: model, tab: tab, page: page, bottomOverlayInset: yieldsBottom ? 0 : bottomInset,
                    systemSafeAreaTop: topInset,
                    systemSafeAreaBottom: yieldsBottom ? 0 : safeArea.bottom
                )
                .padding(.top, page == nil ? topInset : 0)
                .padding(.leading, safeArea.leading).padding(.trailing, safeArea.trailing)
                .ignoresSafeArea(.all, edges: .bottom)
                .allowsHitTesting(isShown)
                .environment(\.orbitPageIsCovered, isCovered || !isShown)
                .transition(.identity)
            }
            if awaitsPage, let tab {
                placeholder(for: tab).zIndex(1).transition(
                    .asymmetric(insertion: .identity, removal: .opacity.animation(OrbitMobileTokens.contentMotion)))
            }
        }
        .animation(OrbitMobileTokens.contentMotion, value: awaitsPage)
    }

    // MARK: - Actions - Subviews

    private func placeholder(for tab: TabStateModel) -> some View {
        Color(uiColor: .systemBackground)
            .overlay(alignment: .top) {
                if let picture = model.tabPictures[tab.id] {
                    Image(uiImage: picture).resizable().scaledToFit()
                } else {
                    OrbitMobileTabFavicon(tab: tab, favicons: browser.core.state.favicons, size: 44, cornerRadius: 10)
                        .frame(maxHeight: .infinity)
                }
            }
            .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
    }

    private func color(of page: MobileBrowserPage?, in tab: TabStateModel?) -> Color {
        Color(
            uiColor: page.map { $0.underPageColor ?? .systemBackground }
                ?? ((tab.map(OrbitMobileTokens.isStartSurface) ?? true) ? .systemGroupedBackground : .systemBackground))
    }
}

/// How much of `page` has loaded along the bottom of its address, scaled without layout.
struct OrbitMobileLoadingProgress: View {
    let page: MobileBrowserPage
    let height: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        if page.live.isLoading {
            let progress = min(1, max(0.08, page.estimatedProgress))
            Rectangle().fill(Color(uiColor: .systemBlue)).frame(height: height)
                .scaleEffect(x: progress, anchor: layoutDirection == .rightToLeft ? .trailing : .leading)
                .animation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion), value: progress)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

/// Two iPad Split View panes separated by a draggable divider gap.
struct OrbitIPadSplitStage: View {
    // MARK: - Types

    private struct DragState: Equatable {
        var isLockedHorizontal: Bool
        var baseRatio: CGFloat
        var displayedFraction: CGFloat
        var isSnappedToCenter = false
        var armedEdge: Edge?
    }

    private final class DragSession { var latest: DragState? }

    // MARK: - Variables

    let model: MobileBrowserRootModel
    let space: SpaceModel
    let members: [TabStateModel]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("orbit.ipad.splitRatio") private var splitRatio: Double = 0.5
    @GestureState private var drag: DragState?
    @State private var session = DragSession()
    @State private var equalizeCount = 0

    // MARK: - Body

    var body: some View {
        GeometryReader { proxy in
            let totalWidth = max(1, proxy.size.width - OrbitMobileTokens.ipadSplitGap)
            let minPane = min(200, totalWidth / 2)
            let range =
                totalWidth > minPane * 2
                ? max(0.28, minPane / totalWidth)...min(0.72, (totalWidth - minPane) / totalWidth) : 0.5...0.5
            let storedRatio = clamp(CGFloat(splitRatio), to: range)
            let isDragging = drag?.isLockedHorizontal == true
            let canUnsplit = groupCount(containing: members[0].id) == 2 && !model.selectedSpaceIsLocked
            let activeRatio =
                drag.flatMap { $0.isLockedHorizontal ? ($0.isSnappedToCenter ? 0.5 : $0.displayedFraction) : nil }
                .map { clamp($0, to: range) } ?? storedRatio
            let leadingWidth = max(minPane, min(totalWidth - minPane, totalWidth * activeRatio))
            let trailingWidth = max(minPane, totalWidth - leadingWidth)
            let effectiveRatio = leadingWidth / (leadingWidth + trailingWidth)
            let armedEdge = isDragging ? drag?.armedEdge : nil

            HStack(spacing: 0) {
                paneCard(members[0], width: leadingWidth, dimmed: armedEdge == .leading)
                Color.clear
                    .frame(width: OrbitMobileTokens.ipadSplitGap)
                    .overlay {
                        if isDragging {
                            Capsule().fill(OrbitMobileTokens.grabberFill).frame(width: 4, height: 36)
                                .allowsHitTesting(false)
                                .transition(.opacity.combined(with: .scale(scale: OrbitMobileTokens.entranceScale)))
                        }
                    }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isDragging)
                    .contentShape(Rectangle().inset(by: -8)).hoverEffect(.highlight).zIndex(5)
                    .accessibilityElement().accessibilityLabel(Text("Resize Split Panes"))
                    .accessibilityValue(Text("\(Int((effectiveRatio * 100).rounded()))%"))
                    .accessibilityAdjustableAction { direction in
                        let delta: Double =
                            switch direction {
                            case .increment: 0.05
                            case .decrement: -0.05
                            @unknown default: 0
                            }
                        guard delta != 0 else { return }
                        let current = Double(effectiveRatio)
                        let next = Double(clamp(CGFloat(current + delta), to: range))
                        guard abs(next - current) > 0.001 else { return }
                        withAnimation(reduceMotion ? nil : OrbitMobileTokens.tabMotion) { splitRatio = next }
                    }
                    .onTapGesture(count: 2) {
                        withAnimation(reduceMotion ? nil : OrbitMobileTokens.tabMotion) { splitRatio = 0.5 }
                        equalizeCount += 1
                    }
                    .gesture(dividerDrag(totalWidth, storedRatio, range, canUnsplit))
                    .onChange(of: drag == nil) { _, isNil in
                        if isNil { session.latest = nil }
                    }
                    .sensoryFeedback(.alignment, trigger: equalizeCount)
                    .sensoryFeedback(.selection, trigger: isDragging && drag?.isSnappedToCenter == true) { $1 && !$0 }
                    .sensoryFeedback(.selection, trigger: armedEdge) { $1 != nil && $1 != $0 }
                paneCard(members[1], width: trailingWidth, dimmed: armedEdge == .trailing)
            }
        }
    }

    // MARK: - Actions

    private func clamp(_ value: CGFloat, to range: ClosedRange<CGFloat>) -> CGFloat {
        min(range.upperBound, max(range.lowerBound, value))
    }

    private func paneCard(_ tab: TabStateModel, width: CGFloat, dimmed: Bool) -> some View {
        OrbitIPadSplitCard(model: model, tab: tab, space: space)
            .frame(width: width).opacity(dimmed ? 0.55 : 1.0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: dimmed)
    }

    private func dividerDrag(
        _ totalWidth: CGFloat, _ storedRatio: CGFloat, _ range: ClosedRange<CGFloat>, _ canUnsplit: Bool
    ) -> some Gesture {
        DragGesture(minimumDistance: 10)
            .updating($drag) { value, state, _ in
                if state == nil {
                    let isHorizontal = abs(value.translation.width) > abs(value.translation.height) * 1.35
                    let initial = DragState(
                        isLockedHorizontal: isHorizontal, baseRatio: storedRatio, displayedFraction: storedRatio)
                    state = initial
                    session.latest = isHorizontal ? initial : nil
                }
                guard var current = state, current.isLockedHorizontal else { return }
                let raw = current.baseRatio + value.translation.width / totalWidth
                let isSnapped = abs((raw - 0.5) * totalWidth) <= 10
                current.displayedFraction = isSnapped ? 0.5 : clamp(raw, to: range)
                current.isSnappedToCenter = isSnapped
                current.armedEdge = canUnsplit ? (raw < 0.18 ? .leading : (raw > 0.82 ? .trailing : nil)) : nil
                state = current
                session.latest = current
            }
            .onEnded { _ in
                let outcome = session.latest
                session.latest = nil
                guard let outcome, outcome.isLockedHorizontal else { return }
                if let armedEdge = outcome.armedEdge {
                    guard canUnsplit else { return }
                    separateSplit(keeping: armedEdge == .leading ? members[1].id : members[0].id)
                } else if outcome.isSnappedToCenter {
                    withAnimation(reduceMotion ? nil : OrbitMobileTokens.tabMotion) { splitRatio = 0.5 }
                } else {
                    splitRatio = Double(outcome.displayedFraction)
                }
            }
    }

    private func groupCount(containing tabID: UUID) -> Int {
        let shown = model.presentedSplitMembers.count
        guard let groupID = space.shownTab(tabID)?.splitGroupID else { return shown }
        return max(shown, space.tabs.models.count { $0.splitGroupID == groupID })
    }

    private func separateSplit(keeping survivorID: UUID) {
        guard !model.selectedSpaceIsLocked, groupCount(containing: survivorID) == 2 else { return }
        model.focusSplitCard(survivorID)
        if model.separateSplit(containing: survivorID) { splitRatio = 0.5 }
    }
}

private struct OrbitIPadSplitCard: View {
    let model: MobileBrowserRootModel
    let tab: TabStateModel
    let space: SpaceModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.ohmAccent) private var ohmAccent

    var body: some View {
        let isFocused = tab.id == model.browser.shownTab?.id
        OrbitMobilePageCardView(
            model: model, tab: tab,
            page: model.pages.residentPage(
                matching: BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)),
            cornerRadius: OrbitMobileTokens.ipadWebViewCornerRadius,
            onFocusTap: isFocused ? nil : { model.focusSplitCard(tab.id) }
        )
        .overlay {
            if isFocused {
                RoundedRectangle(cornerRadius: OrbitMobileTokens.ipadWebViewCornerRadius, style: .continuous)
                    .strokeBorder(
                        ohmAccent.opacity(colorScheme == .dark ? 0.65 : 0.45),
                        lineWidth: 1.5
                    )
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// Pinching out at minimum zoom opens the tab overview; other pinches zoom the page.
struct OrbitMobilePagePinch: UIGestureRecognizerRepresentable {
    // MARK: - Variables

    let page: MobileBrowserPage?
    let canOpen: () -> Bool
    let follow: (_ scale: CGFloat) -> Void
    let end: (_ speed: CGFloat) -> Void
    let cancel: () -> Void

    // MARK: - Actions

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPinchGestureRecognizer {
        let recognizer = UIPinchGestureRecognizer()
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPinchGestureRecognizer, context: Context) {
        context.coordinator.scrollView = page?.webView.scrollView
        context.coordinator.canOpenOverview = canOpen()
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPinchGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began, .changed: follow(recognizer.scale)
        case .ended: end(recognizer.velocity)
        case .cancelled, .failed: cancel()
        default: break
        }
    }

    // MARK: - Types

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        weak var scrollView: UIScrollView?
        var canOpenOverview = false

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard canOpenOverview, let pinch = gestureRecognizer as? UIPinchGestureRecognizer, pinch.scale < 1 else {
                return false
            }
            return scrollView.map { $0.zoomScale <= $0.minimumZoomScale + 0.01 } ?? true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            guard canOpenOverview else { return false }
            if let scrollView { return otherGestureRecognizer === scrollView.pinchGestureRecognizer }
            return otherGestureRecognizer is UIPinchGestureRecognizer
        }
    }
}

extension OrbitMobilePagePinch {
    /// Pinches the window's page into its tabs.
    init(model: MobileBrowserRootModel) {
        let (zoom, drag) = (model.zoom, model.zoom.drag)
        self.init(
            page: model.selectedPage, canOpen: { model.showsPage && !model.selectedSpaceIsLocked },
            follow: { drag.pinch(to: $0, in: model) },
            end: { speed in
                let velocity = CGSize(width: 0, height: speed * drag.window.height * VersoPagePlacement.shrinkHeights)
                if let frame = drag.end(velocity: velocity, in: model) { zoom.open(from: frame) }
            }, cancel: { drag.cancel() })
    }
}
