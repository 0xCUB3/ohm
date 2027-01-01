import SwiftUI

/// The shown tab's page and its swipe neighbors, keeping stable view identity while dragging.
struct OrbitMobilePageStage: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let tabs: [TabStateModel]
    let canAddTab: Bool
    let topBarInset: CGFloat
    let safeArea: EdgeInsets
    let bottomInset: CGFloat
    /// Whether the keyboard took the bar's place. Ohm's own surfaces lay out
    /// above it; WebKit fits a web page to it, so a page's insets stay put.
    let yieldsBottomToKeyboard: Bool

    private var browser: BrowserStore { model.browser }
    private var drag: OrbitMobilePageDrag { model.overview.drag }

    // MARK: - Body

    var body: some View {
        ZStack {
            ForEach(drag.slots(shown: browser.shownTab, neighbor: neighbor, canAdd: canAddTab)) { slot in
                page(in: slot)
                    .modifier(OrbitMobileDraggedPage(drag: drag, side: slot.side, isNew: slot.isNew))
                    .animation(OrbitMobileTokens.contentMotion) {
                        $0.opacity(slot.side != 0 && drag.showsTabs ? 0 : 1)
                    }
                    .zIndex(slot.isNew ? -1 : 0).transition(.identity)
            }
        }
        .onGeometryChange(for: CGSize.self) {
            $0.size
        } action: {
            drag.window = $0
        }
        .onChange(of: drag.isMoving, initial: true) {
            model.tabPictures.prefetch([-1, 1].compactMap { neighbor($0)?.id })
        }
        .gesture(OrbitMobilePagePinch(page: model.selectedPage, drag: drag))
        .modifier(OrbitMobileEdgeBackModifier(model: model, interactiveNeighbor: { neighbor(-1) }))
    }

    // MARK: - Actions - Pages

    private func page(in slot: OrbitMobilePageDrag.Slot) -> some View {
        OrbitMobileStagePage(
            model: model, tab: slot.tab, isShown: slot.side == 0, isLeaving: slot.id == drag.outgoingID,
            isArriving: slot.side == 0 && drag.outgoingID != nil, topInset: safeArea.top + topBarInset,
            safeArea: safeArea, bottomInset: bottomInset, yieldsBottomToKeyboard: yieldsBottomToKeyboard)
    }

    private func neighbor(_ direction: Int) -> TabStateModel? {
        drag.neighbor(direction, of: browser.shownTab, in: tabs)
    }
}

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
        let isAsk =
            OhmAIFeatures.shared.isEnabled && tab?.nativeView == .ask && model.presentation.conversation != nil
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
                    systemSafeAreaBottom: yieldsBottom ? 0 : safeArea.bottom,
                    systemSafeAreaSides: isAsk ? safeArea : EdgeInsets()
                )
                .padding(.top, page == nil ? topInset : 0)
                .padding(.leading, isAsk ? 0 : safeArea.leading).padding(.trailing, isAsk ? 0 : safeArea.trailing)
                .ignoresSafeArea(isAsk ? .container : .all, edges: .bottom)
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
            let minPane: CGFloat = 200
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

/// Applies drag translation, lift, and reveal fade without rebuilding the inner page.
struct OrbitMobileDraggedPage: ViewModifier {
    let drag: OrbitMobilePageDrag
    var side: CGFloat = 0
    var isNew = false

    func body(content: Content) -> some View {
        let position = side + drag.place.travel
        content
            .clipShape(.rect(cornerRadius: drag.isMoving ? OrbitMobileTokens.pageCornerRadius : 0, style: .continuous))
            .animation(drag.settling) {
                $0.modifier(
                    OrbitMobilePagePlacement(
                        position: position, lift: drag.place.lift, isNew: isNew, drawn: side == 0 ? drag.drawn : nil
                    )
                    .ignoredByLayout()
                )
                .scaleEffect(isNew ? 1 - 0.04 * min(1, abs(position)) : 1)
                .opacity(isNew ? 1 - min(1, abs(position)) : 1)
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

    init(page: MobileBrowserPage?, drag: OrbitMobilePageDrag) {
        self.init(
            page: page, canOpen: { drag.overview?.canOpen == true }, follow: drag.pinch, end: drag.endPinch,
            cancel: drag.cancel)
    }
}

/// Applies the shared leading-edge Back gesture to both compact (`OrbitMobilePageStage`) and regular-width iPad
/// (`contentStage`) browsing surfaces, checking native WebKit history live at touch-down and validating page/chat
/// identity before committing.
struct OrbitMobileEdgeBackModifier: ViewModifier {
    // MARK: - Types

    private struct StartSnapshot: Equatable {
        let tabID: UUID?
        let pageID: ObjectIdentifier?
        let navigationCount: Int?
        let chatID: UUID?
    }

    // MARK: - Variables

    let model: MobileBrowserRootModel
    /// When provided (iPhone stage), root Agents edge-back drives `OrbitMobilePageDrag` so the origin webpage slides
    /// in 1:1 under the finger with the exact same spring physics as tab swiping.
    var interactiveNeighbor: (() -> TabStateModel?)? = nil

    @Environment(\.orbitPageIsCovered) private var isCovered
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var offset: CGFloat = 0
    @State private var startSnapshot: StartSnapshot?
    @State private var isInteractiveDrag = false
    @State private var stageWidth: CGFloat = 0

    private var currentSnapshot: StartSnapshot {
        let page = model.selectedPage
        return StartSnapshot(
            tabID: model.browser.shownTab?.id,
            pageID: page.map(ObjectIdentifier.init),
            navigationCount: page?.committedNavigationCount,
            chatID: model.shownChatID
        )
    }

    private var canDriveInteractiveDrag: Bool {
        guard layoutDirection == .leftToRight, model.isOnAgentsStage, model.agentsParentChat == nil,
            let origin = interactiveNeighbor?()
        else { return false }
        return origin.id == model.agentsOriginTabID
    }

    // MARK: - Body

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { stageWidth = $0 }
            .offset(x: offset)
            .onChange(of: model.browser.shownTab?.id) { _, _ in reset() }
            .onChange(of: model.shownChatID) { _, _ in reset() }
            .onChange(of: model.isSceneActive) { _, active in if !active { reset() } }
            .onChange(of: model.selectedSpaceIsLocked) { _, locked in if locked { reset() } }
            .gesture(
                OrbitMobileEdgeBackGesture(
                    isEnabled: !isCovered,
                    canBegin: { [model] in
                        let split = model.presentedSplitMembers
                        if split.count > 1, model.browser.shownTab?.id != split.first?.id { return false }
                        return model.canEdgeStepBack
                    },
                    edgeWidth: 36,
                    containerWidth: stageWidth,
                    layoutDirection: layoutDirection,
                    onBegan: {
                        startSnapshot = currentSnapshot
                        isInteractiveDrag = canDriveInteractiveDrag
                    },
                    onChanged: { delta in
                        guard startSnapshot != nil else { return }
                        let clamped = max(0, delta)
                        if isInteractiveDrag {
                            model.overview.drag.move(
                                by: CGSize(width: clamped, height: 0),
                                canLift: false,
                                canShow: { direction in direction < 0 && interactiveNeighbor?() != nil }
                            )
                        } else {
                            offset = clamped <= 140 ? clamped : 140 + OrbitMobilePageDrag.band(clamped - 140, limit: 60)
                        }
                    },
                    onEnded: { projected, velocity in
                        let matchesStart = startSnapshot == currentSnapshot
                        let wasInteractive = isInteractiveDrag
                        startSnapshot = nil
                        isInteractiveDrag = false
                        if wasInteractive {
                            guard matchesStart, !isCovered, model.canEdgeStepBack else {
                                model.overview.drag.cancel()
                                return
                            }
                            model.overview.drag.end(
                                velocity: CGSize(width: max(0, velocity), height: 0),
                                shown: model.browser.shownTab,
                                canLift: false,
                                show: { direction in
                                    guard direction < 0 else { return false }
                                    return model.showNeighbor(-1)
                                },
                                rested: { model.pages.select() }
                            )
                            return
                        }
                        let threshold = max(96, stageWidth * 0.28)
                        if projected > threshold, matchesStart, !isCovered, model.canEdgeStepBack {
                            offset = 0
                            model.stepBack()
                        } else {
                            withAnimation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion)) {
                                offset = 0
                            }
                        }
                    },
                    onCancelled: {
                        let wasInteractive = isInteractiveDrag
                        startSnapshot = nil
                        isInteractiveDrag = false
                        if wasInteractive {
                            model.overview.drag.cancel()
                        } else {
                            withAnimation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion)) {
                                offset = 0
                            }
                        }
                    }
                )
            )
    }

    private func reset() {
        offset = 0
        startSnapshot = nil
        if isInteractiveDrag {
            isInteractiveDrag = false
            model.overview.drag.cancel()
        }
    }
}

/// Shared leading-edge horizontal pan gesture for stepping back on full-screen stages
/// (webpage core-only Back to opener/chat, Agents to parent/origin) and dismissing the iPad Agents side panel.
struct OrbitMobileEdgeBackGesture: UIGestureRecognizerRepresentable {
    // MARK: - Variables

    let isEnabled: Bool
    var canBegin: () -> Bool = { true }
    let edgeWidth: CGFloat
    let containerWidth: CGFloat
    let layoutDirection: LayoutDirection
    var onBegan: (() -> Void)? = nil
    let onChanged: (CGFloat) -> Void
    let onEnded: (CGFloat, CGFloat) -> Void
    let onCancelled: () -> Void

    // MARK: - Actions

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator(converter: converter) }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        recognizer.isEnabled = isEnabled
        recognizer.delegate = context.coordinator
        sync(context.coordinator)
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        recognizer.isEnabled = isEnabled
        sync(context.coordinator)
    }

    private func sync(_ coordinator: Coordinator) {
        coordinator.isEnabled = isEnabled
        coordinator.canBegin = canBegin
        coordinator.edgeWidth = edgeWidth
        coordinator.containerWidth = containerWidth
        coordinator.isRTL = layoutDirection == .rightToLeft
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        guard let hostView = recognizer.view?.superview ?? recognizer.view else { return }
        let sign: CGFloat = layoutDirection == .rightToLeft ? -1 : 1
        let translation = recognizer.translation(in: hostView).x * sign
        switch recognizer.state {
        case .began:
            UIApplication.shared.dismissKeyboard()
            onBegan?()
            onChanged(translation)
        case .changed:
            onChanged(translation)
        case .ended:
            let velocity = recognizer.velocity(in: hostView).x * sign
            onEnded(translation + velocity * 0.2, velocity)
        case .cancelled, .failed:
            onCancelled()
        default:
            break
        }
    }

    // MARK: - Types

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let converter: CoordinateSpaceConverter
        var isEnabled = false
        var canBegin: () -> Bool = { true }
        var edgeWidth: CGFloat = 36
        var containerWidth: CGFloat = 0
        var isRTL = false

        init(converter: CoordinateSpaceConverter) { self.converter = converter }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard isEnabled, UIApplication.shared.applicationState == .active, canBegin(),
                let pan = gestureRecognizer as? UIPanGestureRecognizer,
                let view = pan.view
            else { return false }
            let local = converter.localLocation
            let translation = converter.localTranslation ?? pan.translation(in: view)
            let startX = local.x - translation.x
            let width = containerWidth > 0 ? containerWidth : view.bounds.width
            let isNearLeadingEdge =
                isRTL ? (startX >= width - edgeWidth && startX <= width) : (startX >= 0 && startX <= edgeWidth)
            guard isNearLeadingEdge else { return false }
            let velocity = pan.velocity(in: view)
            let sign: CGFloat = isRTL ? -1 : 1
            return velocity.x * sign > 0 && abs(velocity.x) > abs(velocity.y) * 1.15
        }
    }
}
