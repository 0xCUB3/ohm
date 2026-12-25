import SwiftUI

/// Whether a chat keeps its latest line in view.
enum OrbitAskScrollFollow {
    // MARK: - Types

    struct Metrics: Equatable {
        let contentOffsetY: CGFloat
        let contentHeight: CGFloat
        let viewportHeight: CGFloat
        var distanceFromBottom: CGFloat { max(0, contentHeight - (contentOffsetY + viewportHeight)) }
    }

    // MARK: - Static Variables

    static let threshold: CGFloat = 24

    /// Whether the person turned the wheel or pressed a key a moment ago.
    @MainActor
    static var scrollsWithoutPhase: Bool {
        #if os(macOS)
            guard let event = NSApp.currentEvent else { return false }
            let isKey = event.type == .keyDown && [115, 116, 126].contains(event.keyCode)
            return (isKey || event.type == .scrollWheel) && ProcessInfo.processInfo.systemUptime - event.timestamp < 0.3
        #else
            return false
        #endif
    }

    // MARK: - Actions

    /// Only the person scrolling up stops following; layout shifts and estimates never do.
    static func follows(
        _ follows: Bool, from old: Metrics, to new: Metrics, phase: ScrollPhase, scrolls: Bool
    ) -> Bool {
        let isPerson = phase == .interacting || phase == .decelerating || (phase == .idle && scrolls)
        if isPerson, new.contentOffsetY < old.contentOffsetY - 0.5, new.distanceFromBottom > 2 { return false }
        return follows || new.distanceFromBottom <= threshold
    }
}

/// Adjusts scroll position as content resizes (before drawing) so chats stay pinned or hold the reading position.
@MainActor
private final class OrbitAskScrollKeeper {
    // MARK: - Static Variables

    private static let stiffness = 14.0

    // MARK: - Variables

    var follows = true
    weak var places: OrbitAskTurnPlaces?
    weak var pace: OrbitAskPace?
    private(set) var isKeeping = false
    var isAtEnd = true
    var phase = ScrollPhase.idle
    var approachEnd: () -> Void = {}
    private var height: CGFloat = 0
    private var width: CGFloat = 0
    private var speed: CGFloat = 0
    private var opening = ContinuousClock.now

    // MARK: - Actions

    func open() { (opening, speed, height, width, isKeeping) = (.now, 0, 0, 0, false) }

    func offset(from offset: CGFloat, height: CGFloat, width: CGFloat, room: CGFloat, start: CGFloat) -> CGFloat? {
        let growth = height - self.height
        let isReflowed = width != self.width
        (self.height, self.width) = (height, width)
        let shift = places?.takeShift() ?? 0
        isKeeping = !follows && shift != 0
        if follows {
            let end = max(start, height - room)
            guard let pace, end > offset, !isReflowed,
                pace.isGliding || (growth > 0 && end - offset < room && .now - opening > .seconds(0.6))
            else {
                speed = 0
                return end
            }
            pace.glide()
            return nil
        }
        return shift == 0 ? nil : offset + shift
    }

    func glide(from offset: CGFloat, room: CGFloat, start: CGFloat, seconds: Double) -> CGFloat? {
        let left = max(start, height - room) - offset
        guard follows, left > 0.5 else {
            speed = 0
            return nil
        }
        // Critically damped spring: starts and stops softly without overshoot regardless of frame duration.
        let push = Self.stiffness * left - speed
        let rest = exp(-Self.stiffness * seconds)
        let still = (left + push * seconds) * rest
        speed = Self.stiffness * still - push * rest
        return offset + min(left, max(left - still, 1))
    }
}

@MainActor
private struct OrbitAskScrollKeeperView {
    let scrollIdentity: AnyHashable
    let keeper: OrbitAskScrollKeeper
    let places: OrbitAskTurnPlaces
    let pace: OrbitAskPace?
    let onMove: ((OrbitAskScrollFollow.Metrics) -> Void)?
    let onMetrics: (OrbitAskScrollFollow.Metrics, OrbitAskScrollFollow.Metrics, Bool) -> Void
    let onUserScrollUp: () -> Void

    fileprivate func hand(to view: Finder) {
        view.keeper = keeper
        (view.onMove, view.onMetrics, view.onUserScrollUp) = (onMove, onMetrics, onUserScrollUp)
        (keeper.places, keeper.pace) = (places, pace)
        pace?.glides = { [weak view] in view?.glide($0) == true }
        keeper.approachEnd = { [weak view] in view?.approachEnd() }
        if view.lastIdentity != scrollIdentity {
            let isSwitch = view.lastIdentity != nil
            view.lastIdentity = scrollIdentity
            if isSwitch { view.resetForNewThread() }
        }
    }
}

#if os(macOS)
    extension OrbitAskScrollKeeperView: NSViewRepresentable {
        final class Finder: NSView {
            var keeper: OrbitAskScrollKeeper?
            var onMove: ((OrbitAskScrollFollow.Metrics) -> Void)?
            var onMetrics: ((OrbitAskScrollFollow.Metrics, OrbitAskScrollFollow.Metrics, Bool) -> Void)?
            var onUserScrollUp: (() -> Void)?
            var lastIdentity: AnyHashable?
            private weak var watched: NSScrollView?
            private var isLiveScrolling = false
            private var isAdjustingBounds = false
            private var lastClipY: CGFloat = 0
            private var lastMetrics: OrbitAskScrollFollow.Metrics?

            override func hitTest(_ point: NSPoint) -> NSView? { nil }

            func resetForNewThread() {
                (lastMetrics, lastClipY, isLiveScrolling) = (nil, 0, false)
                keeper?.follows = true
                keeper?.isAtEnd = true
                keeper?.pace?.stopGliding()
                keeper?.open()
                if let scroll = watched, let content = scroll.documentView {
                    let room = scroll.contentView.bounds.height - scroll.contentInsets.bottom
                    let end = max(-scroll.contentInsets.top, content.frame.height - room)
                    move(scroll.contentView, in: scroll, to: end)
                }
            }

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                guard window != nil else {
                    NotificationCenter.default.removeObserver(self)
                    (watched, isLiveScrolling, lastMetrics) = (nil, false, nil)
                    return
                }
                guard let scroll = enclosingScrollView, scroll !== watched, let content = scroll.documentView else {
                    return
                }
                watched = scroll
                lastClipY = scroll.contentView.bounds.minY
                keeper?.open()
                let center = NotificationCenter.default
                center.removeObserver(self)
                for view in [content, scroll.contentView] {
                    view.postsFrameChangedNotifications = true
                    center.addObserver(
                        self, selector: #selector(keep), name: NSView.frameDidChangeNotification, object: view)
                }
                scroll.contentView.postsBoundsChangedNotifications = true
                center.addObserver(
                    self, selector: #selector(look), name: NSView.boundsDidChangeNotification,
                    object: scroll.contentView)
                center.addObserver(
                    self, selector: #selector(liveScrollStarted), name: NSScrollView.willStartLiveScrollNotification,
                    object: scroll)
                center.addObserver(
                    self, selector: #selector(liveScrollEnded), name: NSScrollView.didEndLiveScrollNotification,
                    object: scroll)
                keep()
            }

            @objc private func liveScrollStarted() {
                isLiveScrolling = true
                if let scroll = watched { lastClipY = scroll.contentView.bounds.minY }
            }

            @objc private func liveScrollEnded() {
                isLiveScrolling = false
                if let scroll = watched { lastClipY = scroll.contentView.bounds.minY }
            }

            /// Single macOS scroll observer driving realization, auto-prepend, rail updates, and follow transitions.
            @objc private func look() {
                guard let scroll = watched, let content = scroll.documentView else { return }
                let clip = scroll.contentView
                let insets = scroll.contentInsets
                let y = clip.bounds.minY
                let room = clip.bounds.height - insets.bottom
                let newMetrics = OrbitAskScrollFollow.Metrics(
                    contentOffsetY: y + insets.top, contentHeight: content.frame.height, viewportHeight: room)
                if !isAdjustingBounds, let keeper, keeper.follows, y < lastClipY - 0.5,
                    max(-insets.top, content.frame.height - room) - y > 2
                {
                    keeper.follows = false
                    keeper.pace?.stopGliding()
                    onUserScrollUp?()
                }
                lastClipY = y
                guard newMetrics != lastMetrics else { return }
                let oldMetrics = lastMetrics
                lastMetrics = newMetrics
                keeper?.places?.look(offset: newMetrics.contentOffsetY, room: newMetrics.viewportHeight)
                let scrolls = OrbitAskScrollFollow.scrollsWithoutPhase
                if isLiveScrolling || scrolls {
                    keeper?.places?.loadEarlierIfNeeded(nearTopOffset: newMetrics.contentOffsetY, isUserScrolling: true)
                }
                onMove?(newMetrics)
                keeper?.isAtEnd = newMetrics.distanceFromBottom <= OrbitAskScrollFollow.threshold
                if scrolls { keeper?.places?.arrive() }
                if let oldMetrics { onMetrics?(oldMetrics, newMetrics, scrolls) }
            }

            func glide(_ seconds: Double) -> Bool {
                guard !isLiveScrolling, let scroll = watched, let keeper else { return false }
                let clip = scroll.contentView
                guard
                    let y = keeper.glide(
                        from: clip.bounds.minY, room: clip.bounds.height - scroll.contentInsets.bottom,
                        start: -scroll.contentInsets.top, seconds: seconds)
                else { return false }
                move(clip, in: scroll, to: y)
                return true
            }

            func approachEnd() {
                guard let scroll = watched, let content = scroll.documentView else { return }
                let clip = scroll.contentView
                let room = clip.bounds.height - scroll.contentInsets.bottom
                let end = content.frame.height - room
                if end - clip.bounds.minY > 2 * room { move(clip, in: scroll, to: end - room / 2) }
            }

            @objc private func keep() {
                defer { look() }
                guard let scroll = watched, let content = scroll.documentView, let keeper else { return }
                let clip = scroll.contentView
                let insets = scroll.contentInsets
                guard
                    let y = keeper.offset(
                        from: clip.bounds.minY, height: content.frame.height, width: clip.bounds.width,
                        room: clip.bounds.height - insets.bottom, start: -insets.top),
                    abs(y - clip.bounds.minY) > 0.25
                else { return }
                if isLiveScrolling, keeper.follows { return }
                move(clip, in: scroll, to: y)
            }

            private func move(_ clip: NSClipView, in scroll: NSScrollView, to y: CGFloat) {
                let priorY = clip.bounds.origin.y
                isAdjustingBounds = true
                clip.setBoundsOrigin(NSPoint(x: clip.bounds.minX, y: y))
                lastClipY = clip.bounds.origin.y
                if clip.bounds.origin.y != priorY { scroll.reflectScrolledClipView(clip) }
                isAdjustingBounds = false
            }
        }

        func makeNSView(context: Context) -> Finder { Finder() }
        func updateNSView(_ view: Finder, context: Context) { hand(to: view) }
    }
#else
    extension OrbitAskScrollKeeperView: UIViewRepresentable {
        final class Finder: UIView {
            var keeper: OrbitAskScrollKeeper?
            var onMove: ((OrbitAskScrollFollow.Metrics) -> Void)?
            var onMetrics: ((OrbitAskScrollFollow.Metrics, OrbitAskScrollFollow.Metrics, Bool) -> Void)?
            var onUserScrollUp: (() -> Void)?
            var lastIdentity: AnyHashable?
            private var watch: [NSKeyValueObservation] = []
            private weak var watched: UIScrollView?
            private var isAdjustingBounds = false
            private var lastOffsetY: CGFloat = 0
            private var lastMetrics: OrbitAskScrollFollow.Metrics?

            func resetForNewThread() {
                (lastMetrics, isAdjustingBounds) = (nil, false)
                keeper?.follows = true
                keeper?.isAtEnd = true
                keeper?.pace?.stopGliding()
                keeper?.open()
                if let scroll = watched {
                    let insets = scroll.adjustedContentInset
                    let end = max(-insets.top, scroll.contentSize.height - (scroll.bounds.height - insets.bottom))
                    isAdjustingBounds = true
                    scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: end), animated: false)
                    lastOffsetY = scroll.contentOffset.y
                    isAdjustingBounds = false
                }
            }

            override func didMoveToWindow() {
                super.didMoveToWindow()
                watch = []
                guard window != nil else {
                    (watched, lastMetrics) = (nil, nil)
                    return
                }
                var parent = superview
                while let view = parent, !(view is UIScrollView) { parent = view.superview }
                guard let scroll = parent as? UIScrollView, scroll !== watched else { return }
                watched = scroll
                lastOffsetY = scroll.contentOffset.y
                lastMetrics = nil
                keeper?.open()
                watch = [
                    scroll.observe(\.contentSize) { [weak self] scroll, _ in
                        MainActor.assumeIsolated { self?.keep(scroll) }
                    },
                    scroll.observe(\.contentOffset) { [weak self] scroll, _ in
                        MainActor.assumeIsolated { self?.look(scroll) }
                    },
                ]
                keep(scroll)
            }

            func glide(_ seconds: Double) -> Bool {
                guard let scroll = watched, let keeper else { return false }
                let insets = scroll.adjustedContentInset
                guard
                    let y = keeper.glide(
                        from: scroll.contentOffset.y, room: scroll.bounds.height - insets.bottom,
                        start: -insets.top, seconds: seconds)
                else { return false }
                isAdjustingBounds = true
                scroll.bounds.origin.y = y
                lastOffsetY = scroll.contentOffset.y
                isAdjustingBounds = false
                return true
            }

            func approachEnd() {
                guard let scroll = watched else { return }
                let room = scroll.bounds.height - scroll.adjustedContentInset.bottom
                let end = scroll.contentSize.height - room
                if end - scroll.contentOffset.y > 2 * room {
                    isAdjustingBounds = true
                    scroll.contentOffset.y = end - room / 2
                    lastOffsetY = scroll.contentOffset.y
                    isAdjustingBounds = false
                }
            }

            /// Single iOS scroll observer driving realization, auto-prepend, rail updates, and follow transitions.
            private func look(_ scroll: UIScrollView) {
                let insets = scroll.adjustedContentInset
                let y = scroll.contentOffset.y
                let room = scroll.bounds.height - insets.top - insets.bottom
                let maxY = max(-insets.top, scroll.contentSize.height - (scroll.bounds.height - insets.bottom))
                let isUserScrolling = scroll.isTracking || scroll.isDragging || scroll.isDecelerating
                let newMetrics = OrbitAskScrollFollow.Metrics(
                    contentOffsetY: y + insets.top, contentHeight: scroll.contentSize.height, viewportHeight: room)
                if !isAdjustingBounds, let keeper, keeper.follows, isUserScrolling, y < lastOffsetY - 0.5,
                    maxY - y > 2
                {
                    keeper.follows = false
                    keeper.pace?.stopGliding()
                    onUserScrollUp?()
                }
                lastOffsetY = y
                guard newMetrics != lastMetrics else { return }
                let oldMetrics = lastMetrics
                lastMetrics = newMetrics
                keeper?.places?.look(offset: newMetrics.contentOffsetY, room: newMetrics.viewportHeight)
                if isUserScrolling {
                    keeper?.places?.loadEarlierIfNeeded(nearTopOffset: newMetrics.contentOffsetY, isUserScrolling: true)
                }
                onMove?(newMetrics)
                keeper?.isAtEnd = newMetrics.distanceFromBottom <= OrbitAskScrollFollow.threshold
                if let oldMetrics { onMetrics?(oldMetrics, newMetrics, false) }
            }

            private func keep(_ scroll: UIScrollView) {
                defer { look(scroll) }
                let insets = scroll.adjustedContentInset
                guard
                    let y = keeper?.offset(
                        from: scroll.contentOffset.y, height: scroll.contentSize.height, width: scroll.bounds.width,
                        room: scroll.bounds.height - insets.bottom, start: -insets.top),
                    abs(y - scroll.contentOffset.y) > 0.25
                else { return }
                // Moving bounds leaves an active scroll gesture running.
                isAdjustingBounds = true
                scroll.bounds.origin.y = y
                lastOffsetY = scroll.contentOffset.y
                isAdjustingBounds = false
            }
        }

        func makeUIView(context: Context) -> Finder {
            let view = Finder()
            view.isUserInteractionEnabled = false
            return view
        }
        func updateUIView(_ view: Finder, context: Context) { hand(to: view) }
    }
#endif

/// A chat's transcript that follows its end until the person scrolls up, realizing only turns near the viewport.
struct OrbitAskTranscriptScrollView<Content: View>: View {
    // MARK: - Types

    private enum Place {
        case latest
        case above
        case aboveUpdates
    }

    // MARK: - Static Variables

    private static var bottomSentinelID: String { "ask-transcript-bottom" }

    // MARK: - Variables

    let scrollIdentity: AnyHashable
    let isRunning: Bool
    var bottomInset: CGFloat = 12
    var scrollToBottomTrigger: Int = 0
    var finder: OrbitAskFinder?
    var quoting: OrbitAskQuoting?
    var pace: OrbitAskPace?
    var onMove: ((OrbitAskScrollFollow.Metrics) -> Void)?
    let places: OrbitAskTurnPlaces
    @ViewBuilder let content: Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var place = Place.latest
    @State private var keeper = OrbitAskScrollKeeper()

    private var isFollowing: Bool { place == .latest }

    // MARK: - Body

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    content
                    Color.clear.frame(height: 1).id(Self.bottomSentinelID)
                }
                .background(alignment: .top) {
                    OrbitAskScrollKeeperView(
                        scrollIdentity: scrollIdentity, keeper: keeper, places: places,
                        pace: reduceMotion ? nil : pace, onMove: onMove,
                        onMetrics: handleMetricsChange, onUserScrollUp: { move(to: .above) }
                    )
                    .frame(height: 1)
                }
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .onScrollPhaseChange { _, newPhase in
                keeper.phase = newPhase
                if newPhase == .interacting { places.arrive() }
            }
            .onChange(of: scrollIdentity) {
                pace?.stopGliding()
                keeper.open()
                goToLatest(proxy, animated: false)
            }
            .onChange(of: finder?.place) { left, place in
                guard let place else { return }
                reach(place.turnID)
                if place.turnID != left?.turnID { proxy.scrollTo(place.turnID, anchor: .top) }
            }
            .task(id: quoting?.goal) {
                guard let quoting, let goal = quoting.goal else { return }
                reach(goal.turnID)
                await quoting.arrive(at: goal, animated: !reduceMotion)
                places.arrive()
                if keeper.isAtEnd { move(to: .latest) }
            }
            .overlay(alignment: .topTrailing) {
                if let finder, finder.isShown {
                    OrbitAskFindBar(finder: finder).padding(8)
                        .transition(
                            .opacity.combined(
                                with: .scale(scale: CGFloat(DesignMotion.entranceScale), anchor: .topTrailing)))
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: finder?.isShown)
            .onChange(of: scrollToBottomTrigger) {
                keeper.open()
                goToLatest(proxy, animated: false)
            }
            .overlay(alignment: .bottomTrailing) {
                if !isFollowing {
                    jumpToBottomButton { goToLatest(proxy, animated: !reduceMotion) }
                        .padding(.trailing, 14).padding(.bottom, bottomInset + 10)
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .opacity.combined(with: .scale(scale: CGFloat(DesignMotion.entranceScale))))
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isFollowing)
            .environment(\.orbitAskHoldPlace, OrbitAskHoldPlace(chat: keeper) { if isFollowing { move(to: .above) } })
        }
    }

    // MARK: - Subviews

    @ViewBuilder
    private func jumpToBottomButton(action: @escaping () -> Void) -> some View {
        let icon = ZStack(alignment: .topTrailing) {
            Image(systemName: "arrow.down").font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.primary).frame(maxWidth: .infinity, maxHeight: .infinity)
            if place == .aboveUpdates {
                Circle().fill(Color.accentColor).frame(width: 6, height: 6).padding(4)
            }
        }
        let button = Button(action: action) {
            #if os(iOS)
                icon.frame(width: 34, height: 34)
            #else
                icon.frame(width: 30, height: 30).orbitGlassSurface(in: Circle(), interactive: true)
                    .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
            #endif
        }.accessibilityLabel("Scroll to latest")
        #if os(iOS)
            button.buttonStyle(.glass).buttonBorderShape(.circle)
        #else
            button.buttonStyle(.plain).help("Scroll to latest")
        #endif
    }

    // MARK: - Actions

    private func handleMetricsChange(
        _ oldMetrics: OrbitAskScrollFollow.Metrics, _ newMetrics: OrbitAskScrollFollow.Metrics, scrolls: Bool
    ) {
        if !places.isLeaving,
            OrbitAskScrollFollow.follows(
                isFollowing, from: oldMetrics, to: newMetrics, phase: keeper.phase, scrolls: scrolls)
        {
            move(to: .latest)
        } else if newMetrics.contentHeight > oldMetrics.contentHeight + 0.5, isRunning, !keeper.isKeeping {
            move(to: .aboveUpdates)
        } else if isFollowing {
            move(to: .above)
        }
    }

    private func move(to place: Place) {
        keeper.follows = place == .latest
        if self.place != place { self.place = place }
    }

    private func reach(_ id: UUID) {
        move(to: .above)
        places.reach(id)
    }

    private func goToLatest(_ proxy: ScrollViewProxy, animated: Bool) {
        move(to: .latest)
        places.arrive()
        guard animated, let pace else { return proxy.scrollTo(Self.bottomSentinelID, anchor: .bottom) }
        keeper.approachEnd()
        pace.glide()
    }
}

/// Keeps the chat where it is while something in it opens; identity compares `chat` so updates skip sibling turns.
struct OrbitAskHoldPlace: Equatable {
    var chat: AnyObject?
    var hold: @MainActor () -> Void = {}
    static func == (one: Self, other: Self) -> Bool { one.chat === other.chat }
    @MainActor func callAsFunction() { hold() }
}

extension EnvironmentValues {
    @Entry var orbitAskHoldPlace = OrbitAskHoldPlace()
}
