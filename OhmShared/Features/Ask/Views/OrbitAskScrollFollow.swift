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
    // MARK: - Static Variables

    private static var bottomSentinelID: String { "ask-transcript-bottom" }

    // MARK: - Variables

    let scrollIdentity: AnyHashable
    let isRunning: Bool
    var bottomInset: CGFloat = 12
    var scrollToBottomTrigger: Int = 0
    @ViewBuilder let content: () -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isFollowing = true
    @State private var hasUnseenUpdates = false
    @State private var scrollPhase: ScrollPhase = .idle
    @State private var jumpToBottomRequest = 0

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
                isFollowing = OrbitAskScrollFollow.follows(
                    isFollowing, from: oldMetrics, to: newMetrics, phase: scrollPhase)
                if isFollowing {
                    hasUnseenUpdates = false
                    // The scroll view keeps its end in view as it grows. This catches what it misses.
                    if newMetrics.distanceFromBottom > 1, scrollPhase == .idle {
                        scrollToBottom(proxy: proxy, animated: false)
                    }
                } else if grew, isRunning {
                    hasUnseenUpdates = true
                }
            }
            .onChange(of: scrollIdentity) { _, _ in
                isFollowing = true
                hasUnseenUpdates = false
                scrollToBottom(proxy: proxy, animated: false)
            }
            .onChange(of: scrollToBottomTrigger) { _, _ in
                isFollowing = true
                hasUnseenUpdates = false
                scrollToBottom(proxy: proxy, animated: !reduceMotion)
            }
            .onChange(of: jumpToBottomRequest) { _, _ in
                isFollowing = true
                hasUnseenUpdates = false
                scrollToBottom(proxy: proxy, animated: !reduceMotion)
            }
            .overlay(alignment: .bottomTrailing) {
                if !isFollowing {
                    jumpToBottomButton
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
        }
    }

    // MARK: - Subviews

    @ViewBuilder
    private var jumpToBottomButton: some View {
        let icon = ZStack(alignment: .topTrailing) {
            Image(systemName: "arrow.down")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if hasUnseenUpdates {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 6, height: 6)
                    .padding(4)
            }
        }

        #if os(iOS)
            Button {
                jumpToBottomRequest += 1
            } label: {
                icon.frame(width: 34, height: 34)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel("Scroll to latest")
        #else
            Button {
                jumpToBottomRequest += 1
            } label: {
                macJumpButtonSurface(icon: icon)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Scroll to latest")
            .help("Scroll to latest")
        #endif
    }

    #if os(macOS)
        private func macJumpButtonSurface(icon: some View) -> some View {
            icon
                .frame(width: 30, height: 30)
                .orbitGlassSurface(in: Circle(), interactive: true)
                .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
        }
    #endif

    // MARK: - Actions

    private func scrollToBottom(proxy: ScrollViewProxy, animated: Bool) {
        if animated {
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo(Self.bottomSentinelID, anchor: .bottom)
            }
        } else {
            proxy.scrollTo(Self.bottomSentinelID, anchor: .bottom)
        }
    }
}
