import SwiftUI

/// Whether a chat keeps its latest line in view.
enum OrbitAskScrollFollow {
    struct Metrics: Equatable {
        let contentOffsetY: CGFloat
        let contentHeight: CGFloat
        /// What no bar or keyboard covers.
        let viewportHeight: CGFloat

        var distanceFromBottom: CGFloat {
            max(0, contentHeight - (contentOffsetY + viewportHeight))
        }
    }

    /// How near the end counts as being there.
    static let threshold: CGFloat = 24

    /// Only the person scrolling up stops a chat following, and only coming back to its end starts it again.
    /// Text that wraps, a card that folds or an estimate that is put right moves the content too, sometimes a moment
    /// after its size changed, and none of that is the person. `scrolls` says they just turned a wheel or pressed a
    /// key that scrolls, which have no phase.
    static func follows(
        _ follows: Bool, from old: Metrics, to new: Metrics, phase: ScrollPhase, scrolls: Bool
    ) -> Bool {
        let isPerson = phase == .interacting || phase == .decelerating || (phase == .idle && scrolls)
        let movedUp = new.contentOffsetY < old.contentOffsetY - 0.5
        // Past the end, the content only springs back.
        if isPerson, movedUp, new.distanceFromBottom > 2 { return false }
        return follows || new.distanceFromBottom <= threshold
    }

    /// Whether the person turned the wheel or pressed a key a moment ago.
    @MainActor
    static var scrollsWithoutPhase: Bool {
        #if os(macOS)
            guard let event = NSApp.currentEvent else { return false }
            // Home, Page Up and the up arrow. Any other key writes.
            let isKey = event.type == .keyDown && [115, 116, 126].contains(event.keyCode)
            guard isKey || event.type == .scrollWheel else { return false }
            return ProcessInfo.processInfo.systemUptime - event.timestamp < 0.3
        #else
            return false
        #endif
    }
}

/// The one that says where a chat is scrolled when its content changes size: at its end while the person follows it, and
/// otherwise where they read. It does so as the size changes, before anything is drawn there, so nothing is ever seen to
/// jump and be put right.
@MainActor
private final class OrbitAskScrollKeeper {
    /// How hard the end pulls, which has the chat there in about a third of a second.
    private static let stiffness = 14.0

    var follows = true
    /// Knows where each turn is, and how far one moved when others above it got another size.
    weak var places: OrbitAskTurnPlaces?
    /// Whether the last change of size was only that.
    private(set) var isKeeping = false
    /// Whether the end is in view.
    var isAtEnd = true
    /// What moves the chat, which nothing that shows goes by.
    var phase = ScrollPhase.idle
    /// Goes most of the way to the end at once, from where nothing between is worth passing by.
    var approachEnd: () -> Void = {}
    /// The clock new words come in by, which the end is glided after rather than leapt to, or nil without motion.
    weak var pace: OrbitAskPace?
    private var height: CGFloat = 0
    private var width: CGFloat = 0
    private var speed: CGFloat = 0
    private var opening = ContinuousClock.now

    /// A chat just opened gets its sizes one after another, which is no movement of its own.
    func open() { (opening, speed, height, width, isKeeping) = (.now, 0, 0, 0, false) }

    /// Where the content goes that stood at `offset`, now that it is `height` high in a view that shows `room` of it.
    func offset(
        from offset: CGFloat, height: CGFloat, width: CGFloat, room: CGFloat, start: CGFloat
    ) -> CGFloat? {
        let growth = height - self.height
        let isReflowed = width != self.width
        (self.height, self.width) = (height, width)
        let shift = places?.takeShift() ?? 0
        isKeeping = !follows && shift != 0
        if follows {
            let end = max(start, height - room)
            // Wrapped anew, the text is where it was. Only what is new comes in.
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

    /// Where the content is `seconds` later on its way from `offset` to its end, or nil once it is there.
    func glide(from offset: CGFloat, room: CGFloat, start: CGFloat, seconds: Double) -> CGFloat? {
        let left = max(start, height - room) - offset
        guard follows, left > 0.5 else {
            speed = 0
            return nil
        }
        // A spring that starts and stops softly and never goes past, however long a frame took.
        let push = Self.stiffness * left - speed
        let rest = exp(-Self.stiffness * seconds)
        let still = (left + push * seconds) * rest
        speed = Self.stiffness * still - push * rest
        // Less than a pixel is rounded away, and would never get there.
        return offset + min(left, max(left - still, 1))
    }
}

#if os(macOS)
    private struct OrbitAskScrollKeeperView: NSViewRepresentable {
        let scrollIdentity: AnyHashable
        let keeper: OrbitAskScrollKeeper
        let places: OrbitAskTurnPlaces
        let pace: OrbitAskPace?
        let isRunning: Bool
        let onMove: ((OrbitAskScrollFollow.Metrics) -> Void)?
        let onMetrics: (OrbitAskScrollFollow.Metrics, OrbitAskScrollFollow.Metrics, Bool) -> Void
        let onUserScrollUp: () -> Void

        final class Finder: NSView {
            var keeper: OrbitAskScrollKeeper?
            var isRunning = false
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
                lastMetrics = nil
                lastClipY = 0
                isLiveScrolling = false
                keeper?.follows = true
                keeper?.isAtEnd = true
                keeper?.pace?.stopGliding()
                keeper?.open()
                if let scroll = watched, let content = scroll.documentView {
                    let clip = scroll.contentView
                    let room = clip.bounds.height - scroll.contentInsets.bottom
                    let end = max(-scroll.contentInsets.top, content.frame.height - room)
                    move(clip, in: scroll, to: end)
                }
            }

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                // One on its way out would tell the places of the next chat where this one was.
                guard window != nil else {
                    NotificationCenter.default.removeObserver(self)
                    watched = nil
                    isLiveScrolling = false
                    lastMetrics = nil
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

            /// Single macOS scroll observer driving turn realization, tail-window auto-prepend, rail updates,
            /// and auto-follow transitions without firing redundant SwiftUI geometry updates every frame.
            @objc private func look() {
                guard let scroll = watched, let content = scroll.documentView else { return }
                let clip = scroll.contentView
                let insets = scroll.contentInsets
                let y = clip.bounds.minY
                let room = clip.bounds.height - insets.bottom
                let newMetrics = OrbitAskScrollFollow.Metrics(
                    contentOffsetY: y + insets.top,
                    contentHeight: content.frame.height,
                    viewportHeight: room)
                if !isAdjustingBounds, let keeper, keeper.follows, y < lastClipY - 0.5 {
                    let end = max(-insets.top, content.frame.height - room)
                    if end - y > 2 {
                        keeper.follows = false
                        keeper.pace?.stopGliding()
                        onUserScrollUp?()
                    }
                }
                lastClipY = y
                guard newMetrics != lastMetrics else { return }
                let oldMetrics = lastMetrics
                lastMetrics = newMetrics
                keeper?.places?.look(offset: newMetrics.contentOffsetY, room: newMetrics.viewportHeight)
                let scrolls = OrbitAskScrollFollow.scrollsWithoutPhase
                if isLiveScrolling || scrolls {
                    keeper?.places?.loadEarlierIfNeeded(
                        nearTopOffset: newMetrics.contentOffsetY, isUserScrolling: true)
                }
                onMove?(newMetrics)
                keeper?.isAtEnd = newMetrics.distanceFromBottom <= OrbitAskScrollFollow.threshold
                if scrolls { keeper?.places?.arrive() }
                if let oldMetrics {
                    onMetrics?(oldMetrics, newMetrics, scrolls)
                }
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
                guard end - clip.bounds.minY > 2 * room else { return }
                move(clip, in: scroll, to: end - room / 2)
            }

            @objc private func keep() {
                defer { look() }
                guard let scroll = watched, let content = scroll.documentView, let keeper else { return }
                let clip = scroll.contentView
                let insets = scroll.contentInsets
                guard
                    let y = keeper.offset(
                        from: clip.bounds.minY, height: content.frame.height, width: clip.bounds.width,
                        room: clip.bounds.height - insets.bottom,
                        start: -insets.top), abs(y - clip.bounds.minY) > 0.25
                else { return }
                if isLiveScrolling, keeper.follows { return }
                move(clip, in: scroll, to: y)
            }

            private func move(_ clip: NSClipView, in scroll: NSScrollView, to y: CGFloat) {
                isAdjustingBounds = true
                clip.setBoundsOrigin(NSPoint(x: clip.bounds.minX, y: y))
                lastClipY = clip.bounds.minY
                scroll.reflectScrolledClipView(clip)
                isAdjustingBounds = false
            }
        }

        func makeNSView(context: Context) -> Finder { Finder() }
        func updateNSView(_ view: Finder, context: Context) { hand(to: view) }
    }
#else
    private struct OrbitAskScrollKeeperView: UIViewRepresentable {
        let scrollIdentity: AnyHashable
        let keeper: OrbitAskScrollKeeper
        let places: OrbitAskTurnPlaces
        let pace: OrbitAskPace?
        let isRunning: Bool
        let onMove: ((OrbitAskScrollFollow.Metrics) -> Void)?
        let onMetrics: (OrbitAskScrollFollow.Metrics, OrbitAskScrollFollow.Metrics, Bool) -> Void
        let onUserScrollUp: () -> Void

        final class Finder: UIView {
            var keeper: OrbitAskScrollKeeper?
            var lastIdentity: AnyHashable?
            private var watch: [NSKeyValueObservation] = []
            private weak var watched: UIScrollView?

            func resetForNewThread() {
                keeper?.follows = true
                keeper?.isAtEnd = true
                keeper?.pace?.stopGliding()
                keeper?.open()
                if let scroll = watched {
                    let insets = scroll.adjustedContentInset
                    let end = max(-insets.top, scroll.contentSize.height - (scroll.bounds.height - insets.bottom))
                    scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: end), animated: false)
                }
            }

            override func didMoveToWindow() {
                super.didMoveToWindow()
                watch = []
                var parent = superview
                while let view = parent, !(view is UIScrollView) { parent = view.superview }
                guard window != nil, let scroll = parent as? UIScrollView else { return }
                watched = scroll
                keeper?.open()
                watch = [
                    scroll.observe(\.contentSize) { [weak self] scroll, _ in
                        MainActor.assumeIsolated { self?.keep(scroll) }
                    },
                    // Has what comes into view laid out before it is drawn.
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
                        from: scroll.contentOffset.y, room: scroll.bounds.height - insets.bottom, start: -insets.top,
                        seconds: seconds)
                else { return false }
                scroll.bounds.origin.y = y
                return true
            }

            func approachEnd() {
                guard let scroll = watched else { return }
                let room = scroll.bounds.height - scroll.adjustedContentInset.bottom
                let end = scroll.contentSize.height - room
                if end - scroll.contentOffset.y > 2 * room { scroll.contentOffset.y = end - room / 2 }
            }

            private func look(_ scroll: UIScrollView) {
                let insets = scroll.adjustedContentInset
                let offsetY = scroll.contentOffset.y + insets.top
                keeper?.places?.look(offset: offsetY, room: scroll.bounds.height - insets.top - insets.bottom)
                if scroll.isTracking || scroll.isDragging || scroll.isDecelerating {
                    keeper?.places?.loadEarlierIfNeeded(nearTopOffset: offsetY, isUserScrolling: true)
                }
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
                // Moving the bounds leaves a scroll under way going.
                scroll.bounds.origin.y = y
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

extension OrbitAskScrollKeeperView {
    fileprivate func hand(to view: Finder) {
        view.keeper = keeper
        #if os(macOS)
            view.isRunning = isRunning
            view.onMove = onMove
            view.onMetrics = onMetrics
            view.onUserScrollUp = onUserScrollUp
        #endif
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

/// A chat's transcript, which follows its end until the person scrolls up. Only the turns near the window are laid out,
/// each before it is seen and as tall as it was, so a chat of any length opens and scrolls as a short one does.
struct OrbitAskTranscriptScrollView<Content: View>: View {
    // MARK: - Types

    /// Where the person reads: with the latest line, or above it with or without something new there.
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
    /// Hears where the chat is each time that changes.
    var onMove: ((OrbitAskScrollFollow.Metrics) -> Void)?
    /// Which of the chat's turns are there, which `OrbitAskTurns` in the content lays out.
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
                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottomSentinelID)
                }
                .background(alignment: .top) {
                    OrbitAskScrollKeeperView(
                        scrollIdentity: scrollIdentity,
                        keeper: keeper,
                        places: places,
                        pace: reduceMotion ? nil : pace,
                        isRunning: isRunning,
                        onMove: onMove,
                        onMetrics: handleMetricsChange,
                        onUserScrollUp: { move(to: .above) }
                    )
                    .frame(height: 1)
                }
            }
            .onScrollPhaseChange { _, newPhase in
                keeper.phase = newPhase
                if newPhase == .interacting { places.arrive() }
            }
            #if !os(macOS)
                .onScrollGeometryChange(for: OrbitAskScrollFollow.Metrics.self) { geometry in
                    let insets = geometry.contentInsets
                    let height = geometry.bounds.height - insets.top - insets.bottom
                    return OrbitAskScrollFollow.Metrics(
                        contentOffsetY: geometry.contentOffset.y + insets.top,
                        contentHeight: geometry.contentSize.height, viewportHeight: height)
                } action: { oldMetrics, newMetrics in
                    onMove?(newMetrics)
                    keeper.isAtEnd = newMetrics.distanceFromBottom <= OrbitAskScrollFollow.threshold
                    let scrolls = OrbitAskScrollFollow.scrollsWithoutPhase
                    if scrolls { places.arrive() }
                    handleMetricsChange(oldMetrics, newMetrics, scrolls: scrolls)
                }
            #endif
            .onChange(of: scrollIdentity) {
                pace?.stopGliding()
                keeper.open()
                goToLatest(proxy, animated: false)
            }
            .onChange(of: finder?.place) { left, place in
                guard let place else { return }
                // Its turn has to be there before the text brings the place itself into view.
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
                    OrbitAskFindBar(finder: finder)
                        .padding(8)
                        .transition(
                            .opacity.combined(
                                with: .scale(scale: CGFloat(DesignMotion.entranceScale), anchor: .topTrailing)))
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: finder?.isShown)
            .onChange(of: scrollToBottomTrigger) {
                // The person's own message is there at once, as in a chat just opened. Only what is told glides in.
                keeper.open()
                goToLatest(proxy, animated: false)
            }
            .overlay(alignment: .bottomTrailing) {
                if !isFollowing {
                    jumpToBottomButton { goToLatest(proxy, animated: !reduceMotion) }
                        .padding(.trailing, 14)
                        .padding(.bottom, bottomInset + 10)
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .opacity.combined(with: .scale(scale: CGFloat(DesignMotion.entranceScale)))
                        )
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
            Image(systemName: "arrow.down")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if place == .aboveUpdates {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 6, height: 6)
                    .padding(4)
            }
        }

        let button = Button(action: action) {
            #if os(iOS)
                icon.frame(width: 34, height: 34)
            #else
                icon
                    .frame(width: 30, height: 30)
                    .orbitGlassSurface(in: Circle(), interactive: true)
                    .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
            #endif
        }
        .accessibilityLabel("Scroll to latest")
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
        // On its way elsewhere, the chat may still be at its end while that is laid out.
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

    /// Leaves the end for turn `id`, and has it laid out if it isn't.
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

/// Keeps the chat where it is while something in it opens, rather than at its end.
struct OrbitAskHoldPlace: Equatable {
    /// What it holds. Told apart by its closure, it would be another one each time a chat changes, to all of its turns.
    var chat: AnyObject?
    var hold: @MainActor () -> Void = {}

    static func == (one: Self, other: Self) -> Bool { one.chat === other.chat }

    @MainActor
    func callAsFunction() { hold() }
}

extension EnvironmentValues {
    @Entry var orbitAskHoldPlace = OrbitAskHoldPlace()
}
