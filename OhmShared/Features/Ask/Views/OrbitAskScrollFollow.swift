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
    private static let threshold: CGFloat = 24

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
    var follows = true
    /// The next growth is of earlier turns, above everything.
    var isGoingBack = false
    private var height: CGFloat = 0

    /// Where the content goes that stood at `offset`, now that it is `height` high in a view that shows `room` of it.
    func offset(from offset: CGFloat, height: CGFloat, room: CGFloat, start: CGFloat) -> CGFloat? {
        let growth = height - self.height
        self.height = height
        if follows { return max(start, height - room) }
        guard isGoingBack, growth > 0.5 else { return nil }
        isGoingBack = false
        return offset + growth
    }
}

#if os(macOS)
    private struct OrbitAskScrollKeeperView: NSViewRepresentable {
        let keeper: OrbitAskScrollKeeper

        final class Finder: NSView {
            var keeper: OrbitAskScrollKeeper?
            private weak var watched: NSScrollView?

            override func hitTest(_ point: NSPoint) -> NSView? { nil }

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                guard let scroll = enclosingScrollView, scroll !== watched, let content = scroll.documentView else {
                    return
                }
                watched = scroll
                let center = NotificationCenter.default
                center.removeObserver(self)
                for view in [content, scroll.contentView] {
                    view.postsFrameChangedNotifications = true
                    center.addObserver(
                        self, selector: #selector(keep), name: NSView.frameDidChangeNotification, object: view)
                }
                keep()
            }

            @objc private func keep() {
                guard let scroll = watched, let content = scroll.documentView, let keeper else { return }
                let clip = scroll.contentView
                let insets = scroll.contentInsets
                guard
                    let y = keeper.offset(
                        from: clip.bounds.minY, height: content.frame.height, room: clip.bounds.height - insets.bottom,
                        start: -insets.top), abs(y - clip.bounds.minY) > 0.25
                else { return }
                clip.setBoundsOrigin(NSPoint(x: clip.bounds.minX, y: y))
                scroll.reflectScrolledClipView(clip)
            }
        }

        func makeNSView(context: Context) -> Finder { Finder() }
        func updateNSView(_ view: Finder, context: Context) { view.keeper = keeper }
    }
#else
    private struct OrbitAskScrollKeeperView: UIViewRepresentable {
        let keeper: OrbitAskScrollKeeper

        final class Finder: UIView {
            var keeper: OrbitAskScrollKeeper?
            private var watch: [NSKeyValueObservation] = []

            override func didMoveToWindow() {
                super.didMoveToWindow()
                watch = []
                var parent = superview
                while let view = parent, !(view is UIScrollView) { parent = view.superview }
                guard window != nil, let scroll = parent as? UIScrollView else { return }
                watch = [
                    scroll.observe(\.contentSize) { [weak self] scroll, _ in
                        MainActor.assumeIsolated { self?.keep(scroll) }
                    }
                ]
                keep(scroll)
            }

            private func keep(_ scroll: UIScrollView) {
                let insets = scroll.adjustedContentInset
                guard
                    let y = keeper?.offset(
                        from: scroll.contentOffset.y, height: scroll.contentSize.height,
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
        func updateUIView(_ view: Finder, context: Context) { view.keeper = keeper }
    }
#endif

/// A chat's transcript, which follows its end until the person scrolls up. Every turn it shows is laid out: a lazy list
/// guesses the heights it hasn't seen, and jumps or shows nothing where a guess was wrong. The latest turns come first,
/// and the ones before them a few at a time while nothing else goes on.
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
    /// How many turns are laid out at first, and how many with each step back.
    private static var opening: Int { 12 }
    private static var step: Int { 3 }

    // MARK: - Variables

    let scrollIdentity: AnyHashable
    let isRunning: Bool
    var bottomInset: CGFloat = 12
    var scrollToBottomTrigger: Int = 0
    var finder: OrbitAskFinder?
    var quoting: OrbitAskQuoting?
    let turnIDs: [UUID]
    /// The chat from the turn at this index on.
    @ViewBuilder let content: (Int) -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var place = Place.latest
    @State private var scrollPhase: ScrollPhase = .idle
    @State private var keeper = OrbitAskScrollKeeper()
    /// The first turn laid out. New turns leave it where it is, so nothing goes from above what the person reads.
    @State private var firstTurn: Int?

    private var isFollowing: Bool { place == .latest }
    private var first: Int { min(firstTurn ?? max(0, turnIDs.count - Self.opening), max(0, turnIDs.count - 1)) }

    // MARK: - Body

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    content(first)
                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottomSentinelID)
                }
                .background(alignment: .top) { OrbitAskScrollKeeperView(keeper: keeper).frame(height: 1) }
            }
            .id(scrollIdentity)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .onScrollPhaseChange { _, newPhase in
                scrollPhase = newPhase
            }
            .onScrollGeometryChange(for: OrbitAskScrollFollow.Metrics.self) { geometry in
                let insets = geometry.contentInsets
                #if os(macOS)
                    // The bounds leave out what the toolbar covers already.
                    let height = geometry.bounds.height - insets.bottom
                #else
                    let height = geometry.bounds.height - insets.top - insets.bottom
                #endif
                return OrbitAskScrollFollow.Metrics(
                    contentOffsetY: geometry.contentOffset.y + insets.top,
                    contentHeight: geometry.contentSize.height, viewportHeight: height)
            } action: { oldMetrics, newMetrics in
                if OrbitAskScrollFollow.follows(
                    isFollowing, from: oldMetrics, to: newMetrics, phase: scrollPhase,
                    scrolls: OrbitAskScrollFollow.scrollsWithoutPhase)
                {
                    move(to: .latest)
                } else if newMetrics.contentHeight > oldMetrics.contentHeight + 0.5, isRunning, !keeper.isGoingBack {
                    move(to: .aboveUpdates)
                } else if isFollowing {
                    move(to: .above)
                }
            }
            .onChange(of: scrollIdentity) { goToLatest(proxy, animated: false) }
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
            .onChange(of: scrollToBottomTrigger) { goToLatest(proxy, animated: !reduceMotion) }
            .task(id: scrollIdentity) {
                firstTurn = max(0, turnIDs.count - Self.opening)
                while let turn = firstTurn, turn > 0 {
                    try? await Task.sleep(for: .milliseconds(40))
                    guard !Task.isCancelled else { return }
                    keeper.isGoingBack = true
                    firstTurn = max(0, turn - Self.step)
                }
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
            .environment(\.orbitAskHoldPlace, OrbitAskHoldPlace { if isFollowing { move(to: .above) } })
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

    private func move(to place: Place) {
        keeper.follows = place == .latest
        if self.place != place { self.place = place }
    }

    /// Leaves the end for turn `id`, and lays it out if it isn't yet.
    private func reach(_ id: UUID) {
        move(to: .above)
        guard let index = turnIDs.firstIndex(of: id), index < first else { return }
        keeper.isGoingBack = true
        firstTurn = index
    }

    private func goToLatest(_ proxy: ScrollViewProxy, animated: Bool) {
        // A scroll under way there would be cut short by one that keeps up with the end.
        self.place = .latest
        keeper.follows = !animated
        let scroll = { proxy.scrollTo(Self.bottomSentinelID, anchor: .bottom) }
        if animated { withAnimation(.easeOut(duration: 0.2), scroll) } else { scroll() }
    }
}

/// Keeps the chat where it is while something in it opens, rather than at its end.
struct OrbitAskHoldPlace {
    var hold: @MainActor () -> Void = {}

    @MainActor
    func callAsFunction() { hold() }
}

extension EnvironmentValues {
    @Entry var orbitAskHoldPlace = OrbitAskHoldPlace()
}
