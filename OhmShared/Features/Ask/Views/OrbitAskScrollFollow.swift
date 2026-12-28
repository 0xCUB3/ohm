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
            let isKey = event.type == .keyDown && [115, 116, 119, 121, 125, 126].contains(event.keyCode)
            return (isKey || event.type == .scrollWheel) && ProcessInfo.processInfo.systemUptime - event.timestamp < 0.3
        #else
            return false
        #endif
    }

    // MARK: - Actions

    static func shouldDisengageOnScrollUp(
        scrollingDeltaY: CGFloat, contentHeight: CGFloat, viewportHeight: CGFloat
    ) -> Bool {
        scrollingDeltaY > 0 && contentHeight > viewportHeight + 2
    }

    /// Only the person scrolling up stops following, and only the person scrolling down near the end resumes it.
    static func follows(
        _ follows: Bool, from old: Metrics, to new: Metrics, phase: ScrollPhase, scrolls: Bool
    ) -> Bool {
        let isPerson = phase == .interacting || phase == .decelerating || (phase == .idle && scrolls)
        if isPerson, new.contentOffsetY < old.contentOffsetY - 0.5, new.distanceFromBottom > 2 { return false }
        if follows { return true }
        return isPerson && new.contentOffsetY > old.contentOffsetY + 0.5 && new.distanceFromBottom <= threshold
    }
}

/// Where the person reads in one chat, kept outside the view that shows it, so that another one opens there.
@MainActor
struct OrbitAskReading {
    /// The turn at an index of the chat's, or nil past them.
    let turnID: (Int) -> UUID?
    let saved: () -> AskReadingPlace?
    /// Nil once they follow the chat's end.
    let save: (AskReadingPlace?) -> Void

    /// The place to go back to, while its turn is where it was.
    var place: AskReadingPlace? { saved().flatMap { turnID($0.index) == $0.turnID ? $0 : nil } }
}

/// Adjusts scroll position as content resizes (before drawing) so chats stay pinned or hold the reading position.
@MainActor
final class OrbitAskScrollKeeper {
    // MARK: - Types

    struct GlideStep: Equatable {
        let offset: CGFloat
        let continues: Bool
    }

    // MARK: - Static Variables

    private static let stiffness = 20.0
    private static let settleDelay: Duration = .seconds(0.6)
    private static let settleDistance: CGFloat = 0.5

    // MARK: - Variables

    var follows = true {
        didSet {
            if !follows {
                speed = 0
                pace?.stopGliding()
            }
        }
    }
    weak var places: OrbitAskTurnPlaces?
    weak var pace: OrbitAskPace?
    private(set) var isKeeping = false
    var isAtEnd = true
    var phase = ScrollPhase.idle
    var approachEnd: () -> Void = {}
    /// Puts the chat where it belongs now.
    var settle: () -> Void = {}
    var reading: OrbitAskReading?
    /// Where the chat opens rather than at its end, until its turns have their heights or the person scrolls.
    var returning: AskReadingPlace?
    /// Where the scroll view puts a chat by itself, again with each change of its height until the person scrolls.
    private(set) var openingAnchor = UnitPoint.bottom
    private var opened: AnyHashable?
    private var tops: (revision: Int, start: Int, all: [CGFloat]) = (-1, 0, [])
    private var height: CGFloat = 0
    private var width: CGFloat = 0
    private var speed: CGFloat = 0
    private var opening = ContinuousClock.now

    // MARK: - Actions

    func open(at now: ContinuousClock.Instant = .now) {
        (opening, speed, height, width, isKeeping) = (now, 0, 0, 0, false)
    }

    /// Chooses the anchor chat `identity` opens with, once, as it is there before anything is laid out.
    func open(_ identity: AnyHashable, at reading: OrbitAskReading?) {
        guard opened != identity else { return }
        (opened, openingAnchor) = (identity, reading?.place == nil ? .bottom : .top)
    }

    func offset(
        from offset: CGFloat, height: CGFloat, width: CGFloat, room: CGFloat, start: CGFloat,
        now: ContinuousClock.Instant = .now
    ) -> CGFloat? {
        let grew = height > self.height
        let isReflowed = width != self.width
        (self.height, self.width) = (height, width)
        let shift = places?.takeShift() ?? 0
        if let returning {
            if now - opening <= Self.settleDelay {
                isKeeping = true
                return self.offset(of: returning).map { min(max(start, $0 + start), max(start, height - room)) }
            }
            self.returning = nil
        }
        isKeeping = !follows && shift != 0
        if follows {
            let end = max(start, height - room)
            let remaining = end - offset
            if let pace, !isReflowed {
                // Layout can deliver several heights between frames. Retarget an active glide once per display tick.
                if pace.isGliding { return remaining < 0 ? end : nil }
                if remaining > Self.settleDistance, remaining < room, now - opening > Self.settleDelay {
                    speed = 0
                    pace.glide()
                    // SwiftUI lays out new words after the display callback. Start moving before this layout draws.
                    guard grew else { return nil }
                    return glide(from: offset, height: height, room: room, start: start, seconds: pace.frameDuration)?
                        .offset
                }
            }
            speed = 0
            pace?.stopGliding()
            return end
        }
        return shift == 0 ? nil : offset + shift
    }

    /// Where `place` is from the top of the chat, as its turns are laid out now.
    private func offset(of place: AskReadingPlace) -> CGFloat? {
        guard let places, let reading, reading.turnID(place.index) == place.turnID else { return nil }
        let top = places.slot(of: place.turnID).top
        let end = reading.turnID(place.index + 1).map { places.slot(of: $0).top } ?? height
        return top + place.depth * max(0, end - top)
    }

    /// Keeps where the person reads, for the next view that shows the chat.
    func note(_ metrics: OrbitAskScrollFollow.Metrics) {
        guard let places, let reading, returning == nil, metrics.viewportHeight > 0 else { return }
        guard !follows else { return reading.save(nil) }
        if tops.revision != places.topsRevision {
            let visible = places.visibleTops()
            tops = (places.topsRevision, visible.startIndex, visible.tops)
        }
        guard !tops.all.isEmpty else { return }
        let position = tops.all.lastIndex { $0 <= metrics.contentOffsetY } ?? 0
        let (top, index) = (tops.all[position], tops.start + position)
        let end = position + 1 < tops.all.count ? tops.all[position + 1] : metrics.contentHeight
        let known = reading.saved()
        guard let turnID = known?.index == index ? known?.turnID : reading.turnID(index), end > top else { return }
        reading.save(
            AskReadingPlace(turnID: turnID, index: index, depth: max(0, metrics.contentOffsetY - top) / (end - top)))
    }

    func glide(from offset: CGFloat, height: CGFloat, room: CGFloat, start: CGFloat, seconds: Double) -> GlideStep? {
        guard follows else { return nil }
        let end = max(start, height - room)
        let left = end - offset
        guard left > Self.settleDistance else {
            // A folding row can briefly bring the end back to us. Let momentum decay while pinned.
            speed *= exp(-Self.stiffness * max(0, seconds))
            if speed < Self.stiffness * Self.settleDistance { speed = 0 }
            return GlideStep(offset: end, continues: speed > 0)
        }
        guard seconds > 0 else { return GlideStep(offset: offset, continues: true) }
        // Critically damped spring: starts and stops softly without overshoot regardless of frame duration.
        let push = Self.stiffness * left - speed
        let rest = exp(-Self.stiffness * seconds)
        let still = (left + push * seconds) * rest
        let step = min(left, max(left - still, 0))
        speed = Self.stiffness * still - push * rest
        return GlideStep(offset: offset + step, continues: true)
    }
}

@MainActor
private struct OrbitAskScrollKeeperView {
    let scrollIdentity: AnyHashable
    let keeper: OrbitAskScrollKeeper
    let places: OrbitAskTurnPlaces
    let pace: OrbitAskPace?
    let reading: OrbitAskReading?
    let onMove: ((OrbitAskScrollFollow.Metrics) -> Void)?
    let onMetrics: (OrbitAskScrollFollow.Metrics, OrbitAskScrollFollow.Metrics, Bool) -> Void
    let onUserScrollUp: () -> Void

    fileprivate func hand(to view: Finder) {
        view.keeper = keeper
        (view.onMove, view.onMetrics, view.onUserScrollUp) = (onMove, onMetrics, onUserScrollUp)
        (keeper.places, keeper.pace, keeper.reading) = (places, pace, reading)
        pace?.glides = { [weak view] in view?.glide($0) == true }
        keeper.approachEnd = { [weak view] in view?.approachEnd() }
        keeper.settle = { [weak view] in view?.keep() }
        if view.lastIdentity != scrollIdentity {
            let isSwitch = view.lastIdentity != nil
            view.lastIdentity = scrollIdentity
            keeper.returning = reading?.place
            let opensAtEnd = keeper.returning == nil
            (keeper.follows, keeper.isAtEnd) = (opensAtEnd, opensAtEnd)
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
            private var scrollMonitor: Any?
            private var isLiveScrolling = false
            private var isAdjustingBounds = false
            private var lastUserScrollTime: CFTimeInterval = 0
            private var lastClipY: CGFloat = 0
            private var roundingError: CGFloat = 0
            private var lastMetrics: OrbitAskScrollFollow.Metrics?
            private var lastReportedMetrics: OrbitAskScrollFollow.Metrics?
            private var lastReportedAtEnd: Bool?

            private var isRecentWheelScroll: Bool {
                ProcessInfo.processInfo.systemUptime - lastUserScrollTime < 0.3
            }

            private var isUserScrollingActive: Bool {
                isLiveScrolling || isRecentWheelScroll
            }

            override func hitTest(_ point: NSPoint) -> NSView? { nil }

            func resetForNewThread() {
                (lastMetrics, lastReportedMetrics, lastReportedAtEnd) = (nil, nil, nil)
                (lastClipY, roundingError, isLiveScrolling, lastUserScrollTime) = (0, 0, false, 0)
                keeper?.pace?.stopGliding()
                keeper?.open()
                guard keeper?.returning == nil else { return keep() }
                if let scroll = watched, let content = scroll.documentView {
                    let room = scroll.contentView.bounds.height - scroll.contentInsets.bottom
                    let end = max(-scroll.contentInsets.top, content.frame.height - room)
                    move(scroll.contentView, in: scroll, to: end, gliding: false)
                    syncMetricsAfterProgrammaticMove()
                }
            }

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                guard window != nil else {
                    NotificationCenter.default.removeObserver(self)
                    removeScrollMonitor()
                    (watched, isLiveScrolling, lastUserScrollTime, lastMetrics) = (nil, false, 0, nil)
                    (lastReportedMetrics, lastReportedAtEnd) = (nil, nil)
                    return
                }
                guard let scroll = enclosingScrollView, scroll !== watched, let content = scroll.documentView else {
                    return
                }
                watched = scroll
                lastClipY = scroll.contentView.bounds.minY
                roundingError = 0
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
                    self, selector: #selector(lookNotification), name: NSView.boundsDidChangeNotification,
                    object: scroll.contentView)
                center.addObserver(
                    self, selector: #selector(liveScrollStarted), name: NSScrollView.willStartLiveScrollNotification,
                    object: scroll)
                center.addObserver(
                    self, selector: #selector(liveScrollEnded), name: NSScrollView.didEndLiveScrollNotification,
                    object: scroll)
                installScrollMonitor()
                keep()
            }

            private func installScrollMonitor() {
                guard scrollMonitor == nil else { return }
                scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                    MainActor.assumeIsolated { self?.handleScrollWheel(event) }
                    return event
                }
            }

            private func removeScrollMonitor() {
                if let scrollMonitor {
                    NSEvent.removeMonitor(scrollMonitor)
                    self.scrollMonitor = nil
                }
            }

            private func handleScrollWheel(_ event: NSEvent) {
                guard let window, event.window === window, let scroll = watched, !scroll.isHiddenOrHasHiddenAncestor
                else { return }
                if event.momentumPhase == .ended || event.momentumPhase == .cancelled {
                    lastUserScrollTime = 0
                    return
                }
                guard event.phase != .ended, event.phase != .cancelled else { return }
                let pointInScroll = scroll.convert(event.locationInWindow, from: nil)
                guard scroll.bounds.contains(pointInScroll) else { return }
                guard abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) else { return }
                if let root = window.contentView?.superview {
                    let hit = root.hitTest(event.locationInWindow)
                    guard hit === scroll || hit?.enclosingScrollView === scroll else { return }
                }
                let room = scroll.contentView.bounds.height - scroll.contentInsets.bottom
                let contentHeight = scroll.documentView?.frame.height ?? 0
                guard contentHeight > room + 2 else { return }
                lastUserScrollTime = ProcessInfo.processInfo.systemUptime
                if let keeper, keeper.follows,
                    OrbitAskScrollFollow.shouldDisengageOnScrollUp(
                        scrollingDeltaY: event.scrollingDeltaY, contentHeight: contentHeight, viewportHeight: room)
                {
                    keeper.follows = false
                    onUserScrollUp?()
                }
            }

            private func isScrollerDrag(in scroll: NSScrollView) -> Bool {
                guard let event = NSApp.currentEvent,
                    event.type == .leftMouseDown || event.type == .leftMouseDragged,
                    let scroller = scroll.verticalScroller, !scroller.isHidden
                else { return false }
                return scroller.frame.contains(scroll.convert(event.locationInWindow, from: nil))
            }

            @objc private func liveScrollStarted() {
                isLiveScrolling = true
                if let scroll = watched { lastClipY = scroll.contentView.bounds.minY }
            }

            @objc private func liveScrollEnded() {
                isLiveScrolling = false
                if let scroll = watched { lastClipY = scroll.contentView.bounds.minY }
            }

            @objc private func lookNotification() {
                look(fromKeep: false)
            }

            /// Single macOS scroll observer driving realization, auto-prepend, rail updates, and follow transitions.
            private func look(fromKeep: Bool) {
                guard let scroll = watched, let content = scroll.documentView else { return }
                let clip = scroll.contentView
                let insets = scroll.contentInsets
                let y = clip.bounds.minY
                if isAdjustingBounds {
                    lastClipY = y
                    return
                }
                let room = clip.bounds.height - insets.bottom
                let newMetrics = OrbitAskScrollFollow.Metrics(
                    contentOffsetY: y + insets.top, contentHeight: content.frame.height, viewportHeight: room)
                let scrolls =
                    !fromKeep
                    && (OrbitAskScrollFollow.scrollsWithoutPhase || isRecentWheelScroll || isScrollerDrag(in: scroll))
                if !fromKeep, let keeper, keeper.follows, isUserScrollingActive || scrolls, y < lastClipY - 0.5,
                    max(-insets.top, content.frame.height - room) - y > 2
                {
                    keeper.follows = false
                    onUserScrollUp?()
                }
                if lastClipY != y { roundingError = 0 }
                lastClipY = y
                guard newMetrics != lastMetrics else { return }
                let oldMetrics = lastMetrics
                lastMetrics = newMetrics
                keeper?.places?.look(offset: newMetrics.contentOffsetY, room: newMetrics.viewportHeight)
                if keeper?.returning != nil {
                    if isLiveScrolling || scrolls {
                        keeper?.returning = nil
                    } else if !fromKeep {
                        // The scroll view opens at its end by itself.
                        return keep()
                    }
                }
                if isLiveScrolling || scrolls {
                    keeper?.places?.loadEarlierIfNeeded(nearTopOffset: newMetrics.contentOffsetY, isUserScrolling: true)
                }
                reportMoveIfNeeded(newMetrics)
                keeper?.isAtEnd = newMetrics.distanceFromBottom <= OrbitAskScrollFollow.threshold
                if scrolls { keeper?.places?.arrive() }
                if let oldMetrics, !fromKeep || keeper?.isKeeping != true {
                    onMetrics?(oldMetrics, newMetrics, scrolls)
                }
                keeper?.note(newMetrics)
            }

            private func reportMoveIfNeeded(_ metrics: OrbitAskScrollFollow.Metrics) {
                guard let onMove else { return }
                // The rail follows the destination, so each new line doesn't toggle its next arrow twice.
                var metrics = metrics
                if keeper?.pace?.isGliding == true, !isUserScrollingActive {
                    let end = max(0, metrics.contentHeight - metrics.viewportHeight)
                    metrics = .init(
                        contentOffsetY: end, contentHeight: metrics.contentHeight,
                        viewportHeight: metrics.viewportHeight)
                }
                let atEnd = metrics.distanceFromBottom < 2
                let shouldReport =
                    lastReportedMetrics == nil
                    || atEnd != lastReportedAtEnd
                    || abs(metrics.contentHeight - (lastReportedMetrics?.contentHeight ?? -1)) > 0.5
                    || abs(metrics.viewportHeight - (lastReportedMetrics?.viewportHeight ?? -1)) > 0.5
                    || abs(metrics.contentOffsetY - (lastReportedMetrics?.contentOffsetY ?? -1)) >= 8
                guard shouldReport else { return }
                lastReportedMetrics = metrics
                lastReportedAtEnd = atEnd
                onMove(metrics)
            }

            private func syncMetricsAfterProgrammaticMove() {
                guard let scroll = watched, let content = scroll.documentView else { return }
                let clip = scroll.contentView
                let insets = scroll.contentInsets
                let room = clip.bounds.height - insets.bottom
                let metrics = OrbitAskScrollFollow.Metrics(
                    contentOffsetY: clip.bounds.minY + insets.top, contentHeight: content.frame.height,
                    viewportHeight: room)
                lastClipY = clip.bounds.minY
                lastMetrics = metrics
                keeper?.places?.look(offset: metrics.contentOffsetY, room: metrics.viewportHeight)
                keeper?.isAtEnd = metrics.distanceFromBottom <= OrbitAskScrollFollow.threshold
                reportMoveIfNeeded(metrics)
                keeper?.note(metrics)
            }

            func glide(_ seconds: Double) -> Bool {
                guard !isUserScrollingActive, let scroll = watched, let content = scroll.documentView, let keeper
                else { return false }
                let clip = scroll.contentView
                guard
                    let step = keeper.glide(
                        from: clip.bounds.minY + roundingError, height: content.frame.height,
                        room: clip.bounds.height - scroll.contentInsets.bottom,
                        start: -scroll.contentInsets.top, seconds: seconds)
                else { return false }
                move(clip, in: scroll, to: step.offset, gliding: step.continues)
                if !step.continues { syncMetricsAfterProgrammaticMove() }
                return step.continues
            }

            func approachEnd() {
                guard let scroll = watched, let content = scroll.documentView else { return }
                let clip = scroll.contentView
                let room = clip.bounds.height - scroll.contentInsets.bottom
                let end = content.frame.height - room
                if end - clip.bounds.minY > 2 * room {
                    move(clip, in: scroll, to: end - room / 2, gliding: false)
                    syncMetricsAfterProgrammaticMove()
                }
            }

            @objc func keep() {
                defer { look(fromKeep: true) }
                guard let scroll = watched, let content = scroll.documentView, let keeper else { return }
                let clip = scroll.contentView
                let insets = scroll.contentInsets
                if isUserScrollingActive, keeper.follows { return }
                if !keeper.follows || keeper.pace?.isGliding != true { roundingError = 0 }
                guard
                    let y = keeper.offset(
                        from: clip.bounds.minY, height: content.frame.height, width: clip.bounds.width,
                        room: clip.bounds.height - insets.bottom, start: -insets.top)
                else { return }
                move(clip, in: scroll, to: y, gliding: keeper.pace?.isGliding == true)
            }

            private func move(_ clip: NSClipView, in scroll: NSScrollView, to y: CGFloat, gliding: Bool) {
                // Keep fractional progress in the spring even when the clip hasn't moved a whole pixel yet.
                let scale = window?.backingScaleFactor ?? 1
                let target = gliding ? (y * scale).rounded() / scale : y
                roundingError = y - target
                guard target != clip.bounds.minY else { return }
                isAdjustingBounds = true
                clip.setBoundsOrigin(NSPoint(x: clip.bounds.minX, y: target))
                lastClipY = clip.bounds.minY
                scroll.reflectScrolledClipView(clip)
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
                keeper?.pace?.stopGliding()
                keeper?.open()
                guard keeper?.returning == nil else { return keep() }
                if let scroll = watched {
                    let insets = scroll.adjustedContentInset
                    let end = max(-insets.top, scroll.contentSize.height - (scroll.bounds.height - insets.bottom))
                    isAdjustingBounds = true
                    scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: end), animated: false)
                    lastOffsetY = scroll.contentOffset.y
                    isAdjustingBounds = false
                    look(scroll, fromKeep: true)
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
                guard let scroll = watched, !scroll.isTracking, !scroll.isDragging, !scroll.isDecelerating, let keeper
                else { return false }
                let insets = scroll.adjustedContentInset
                guard
                    let step = keeper.glide(
                        from: scroll.contentOffset.y, height: scroll.contentSize.height,
                        room: scroll.bounds.height - insets.bottom,
                        start: -insets.top, seconds: seconds)
                else { return false }
                isAdjustingBounds = true
                scroll.bounds.origin.y = step.offset
                lastOffsetY = scroll.contentOffset.y
                isAdjustingBounds = false
                return step.continues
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
            private func look(_ scroll: UIScrollView, fromKeep: Bool = false) {
                let insets = scroll.adjustedContentInset
                let y = scroll.contentOffset.y
                let room = scroll.bounds.height - insets.top - insets.bottom
                let maxY = max(-insets.top, scroll.contentSize.height - (scroll.bounds.height - insets.bottom))
                let isUserScrolling = scroll.isTracking || scroll.isDragging || scroll.isDecelerating
                let newMetrics = OrbitAskScrollFollow.Metrics(
                    contentOffsetY: y + insets.top, contentHeight: scroll.contentSize.height, viewportHeight: room)
                if !isAdjustingBounds, !fromKeep, let keeper, keeper.follows, isUserScrolling, y < lastOffsetY - 0.5,
                    maxY - y > 2
                {
                    keeper.follows = false
                    onUserScrollUp?()
                }
                lastOffsetY = y
                guard newMetrics != lastMetrics else { return }
                let oldMetrics = lastMetrics
                lastMetrics = newMetrics
                keeper?.places?.look(offset: newMetrics.contentOffsetY, room: newMetrics.viewportHeight)
                if !isAdjustingBounds, keeper?.returning != nil {
                    if isUserScrolling {
                        keeper?.returning = nil
                    } else if !fromKeep {
                        return keep(scroll)
                    }
                }
                if isUserScrolling {
                    keeper?.places?.loadEarlierIfNeeded(nearTopOffset: newMetrics.contentOffsetY, isUserScrolling: true)
                    if !isAdjustingBounds { keeper?.places?.arrive() }
                }
                onMove?(newMetrics)
                keeper?.isAtEnd = newMetrics.distanceFromBottom <= OrbitAskScrollFollow.threshold
                if let oldMetrics, !isAdjustingBounds && !fromKeep || keeper?.isKeeping != true {
                    onMetrics?(oldMetrics, newMetrics, !fromKeep && isUserScrolling)
                }
                keeper?.note(newMetrics)
            }

            func keep() {
                guard let scroll = watched else { return }
                keep(scroll)
            }

            private func keep(_ scroll: UIScrollView) {
                defer { look(scroll, fromKeep: true) }
                if scroll.isTracking || scroll.isDragging || scroll.isDecelerating, keeper?.follows == true {
                    return
                }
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
    /// Where the person left the chat, which opens there. Without it, or while they follow it, it opens at its end.
    var reading: OrbitAskReading?
    let places: OrbitAskTurnPlaces
    @ViewBuilder let content: Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.ohmAccent) private var ohmAccent
    @State private var place = Place.latest
    @State private var keeper = OrbitAskScrollKeeper()

    private var isFollowing: Bool { place == .latest }

    // MARK: - Body

    var body: some View {
        let _ = keeper.open(scrollIdentity, at: reading)
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    content
                    Color.clear.frame(height: 1).id(Self.bottomSentinelID)
                }
                .background(alignment: .top) {
                    OrbitAskScrollKeeperView(
                        scrollIdentity: scrollIdentity, keeper: keeper, places: places,
                        pace: reduceMotion ? nil : pace, reading: reading, onMove: onMove,
                        onMetrics: handleMetricsChange, onUserScrollUp: { move(to: .above) }
                    )
                    .frame(height: 1)
                }
            }
            .defaultScrollAnchor(keeper.openingAnchor, for: .initialOffset)
            // SwiftUI otherwise moves to the new end after the keeper has positioned the clip during layout.
            .transaction { transaction in
                if isRunning { transaction.scrollContentOffsetAdjustmentBehavior = .disabled }
            }
            #if os(iOS)
                // The message field growing or the keyboard coming up leaves less room without resizing the chat.
                .onScrollGeometryChange(for: CGFloat.self) {
                    $0.containerSize.height - $0.contentInsets.bottom
                } action: { _, _ in
                    if keeper.follows { keeper.settle() }
                }
            #endif
            .onScrollPhaseChange { _, newPhase in
                keeper.phase = newPhase
                if newPhase == .interacting { places.arrive() }
            }
            .onChange(of: scrollIdentity) {
                pace?.stopGliding()
                keeper.open()
                #if os(iOS)
                    if reading?.place == nil { goToLatest(proxy, animated: false) }
                #else
                    if reading?.place == nil { move(to: .latest) }
                #endif
            }
            .task(id: scrollIdentity) {
                // The chat's turns are known by now. Those around the place the person left it at get their heights.
                guard let goal = keeper.returning?.turnID else { return }
                move(to: .above)
                places.reach(goal)
                keeper.settle()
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
                            reduceMotion
                                ? .opacity
                                : .opacity.combined(with: .scale(scale: OhmMotion.entranceScale, anchor: .topTrailing))
                        )
                }
            }
            .animation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: finder?.isShown)
            .onChange(of: scrollToBottomTrigger) {
                keeper.open()
                goToLatest(proxy, animated: false)
            }
            .overlay(alignment: .bottomTrailing) {
                if !isFollowing {
                    jumpToBottomButton { goToLatest(proxy, animated: !reduceMotion) }
                        .padding(.trailing, 14).padding(.bottom, bottomInset + 10)
                        .transition(reduceMotion ? .opacity : OhmMotion.inPlaceTransition)
                }
            }
            .animation(OhmMotion.resolved(OhmMotion.micro, reduceMotion: reduceMotion), value: isFollowing)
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
                Circle().fill(ohmAccent).frame(width: 6, height: 6).padding(4)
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
        guard keeper.returning == nil else { return }
        if places.isLeaving {
            if !isFollowing, newMetrics.contentHeight > oldMetrics.contentHeight + 0.5, isRunning, !keeper.isKeeping {
                move(to: .aboveUpdates)
            }
            return
        }
        if OrbitAskScrollFollow.follows(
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
        keeper.returning = nil
        move(to: .above)
        places.reach(id)
    }

    private func goToLatest(_ proxy: ScrollViewProxy, animated: Bool) {
        keeper.returning = nil
        reading?.save(nil)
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
