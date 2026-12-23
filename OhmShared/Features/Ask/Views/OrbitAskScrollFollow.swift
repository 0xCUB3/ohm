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
    /// Text that wraps, a card that folds or an estimate that is put right moves the content too, and none of
    /// that is the person.
    static func follows(_ follows: Bool, from old: Metrics, to new: Metrics, phase: ScrollPhase) -> Bool {
        let isLaidOutAlike =
            abs(new.contentHeight - old.contentHeight) < 0.5 && abs(new.viewportHeight - old.viewportHeight) < 0.5
        // A mouse wheel or the keyboard scrolls without a phase.
        let isPerson = phase == .interacting || phase == .decelerating || (phase == .idle && isLaidOutAlike)
        let movedUp = new.contentOffsetY < old.contentOffsetY - 0.5
        // Past the end, the content only springs back.
        if isPerson, movedUp, new.distanceFromBottom > 2 { return false }
        return follows || new.distanceFromBottom <= threshold
    }
}

/// Shared Ask transcript scroll container with native macOS 15 / iOS 18 scroll-phase
/// and scroll-geometry tracking. Unpins only when the person actively drags away from
/// the bottom, stays pinned across streaming deltas, math layout growth, and approval
/// cards, and shows a minimal circular jump-to-bottom button while scrolled up.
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
    @ViewBuilder let content: () -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var place = Place.latest
    @State private var scrollPhase: ScrollPhase = .idle

    private var isFollowing: Bool { place == .latest }

    // MARK: - Body

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    content()
                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottomSentinelID)
                }
            }
            .id(scrollIdentity)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(isFollowing ? .bottom : .top, for: .sizeChanges)
            .onScrollPhaseChange { _, newPhase in
                scrollPhase = newPhase
            }
            .onScrollGeometryChange(for: OrbitAskScrollFollow.Metrics.self) { geometry in
                let insets = geometry.contentInsets
                return OrbitAskScrollFollow.Metrics(
                    contentOffsetY: geometry.contentOffset.y + insets.top,
                    contentHeight: geometry.contentSize.height,
                    viewportHeight: geometry.bounds.height - insets.top - insets.bottom
                )
            } action: { oldMetrics, newMetrics in
                let grew = newMetrics.contentHeight > oldMetrics.contentHeight + 0.5
                if OrbitAskScrollFollow.follows(isFollowing, from: oldMetrics, to: newMetrics, phase: scrollPhase) {
                    place = .latest
                    // The scroll view keeps its end in view as it grows. This catches what it misses.
                    if newMetrics.distanceFromBottom > 1, scrollPhase == .idle {
                        goToLatest(proxy, animated: false)
                    }
                } else if grew, isRunning {
                    place = .aboveUpdates
                } else if isFollowing {
                    place = .above
                }
            }
            .onChange(of: scrollIdentity) { goToLatest(proxy, animated: false) }
            .onChange(of: finder?.place) { left, place in
                guard let place else { return }
                self.place = .above
                // Its turn has to be there before the text brings the place itself into view.
                if place.turnID != left?.turnID { proxy.scrollTo(place.turnID, anchor: .top) }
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
            .environment(\.orbitAskHoldPlace, OrbitAskHoldPlace { if isFollowing { place = .above } })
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

    private func goToLatest(_ proxy: ScrollViewProxy, animated: Bool) {
        place = .latest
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
