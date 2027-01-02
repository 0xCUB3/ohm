import SwiftUI

/// A wide window as an open book: the browser on the left leaf, its agents on the right one and a spine to drag between
/// them. Where there can be no agents, as in Private Browsing, it is one page.
struct VersoBook: View {
    // MARK: - Static Variables

    private static let standardShare = 0.62
    private static let leastWidth: CGFloat = 320
    private static let spineWidth: CGFloat = 12

    // MARK: - Variables

    let model: MobileBrowserRootModel
    let transientBrowsing: BrowserTransientBrowsingCoordinator
    /// Whether the address field is up over the bar.
    let isComposing: Bool
    let privateBrowsing: MobilePrivateBrowsingSwitch

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    /// The left leaf's share of the window, which each window keeps.
    @SceneStorage("verso.spine") private var share = standardShare
    @SceneStorage("verso.showsAgents") private var showsAgents = true
    /// Where a finger has the spine.
    @GestureState private var held: Double?
    @State private var width: CGFloat = 0
    @State private var resets = 0

    private var isOpen: Bool { model.offersAgents && showsAgents }
    private var availableWidth: CGFloat { max(1, width - Self.spineWidth) }
    private var collapseThreshold: Double { 1 - 44 / availableWidth }
    private var willClose: Bool { held.map { $0 >= collapseThreshold } ?? false }
    /// How far the spine goes either way. Where both leaves would be too narrow, they are even.
    private var shares: ClosedRange<Double> {
        let least = Double(Self.leastWidth / availableWidth)
        return least < 0.5 ? least...(1 - least) : 0.5...0.5
    }
    private var shownShare: Double { clamped(held ?? share) }

    // MARK: - Body

    var body: some View {
        HStack(spacing: 0) {
            OrbitIPadShellView(
                model: model, transientBrowsing: transientBrowsing,
                isComposing: isComposing,
                privateBrowsing: privateBrowsing, showsAgents: isOpen, toggleAgents: toggleAgents
            )
            .equatable()
            .frame(maxWidth: .infinity)
            .overlay(alignment: .bottom) { VersoApprovalLip(model: model).padding(18) }
            if isOpen {
                HStack(spacing: 0) {
                    spine
                    rightLeaf.frame(width: availableWidth * (1 - shownShare))
                        .opacity(willClose ? 0.5 : 1)
                        .sensoryFeedback(.alignment, trigger: willClose) { !$0 && $1 }
                }
                .transition(reduceMotion ? .opacity : .move(edge: .trailing))
            }
        }
        .clipped()
        .background(Color(uiColor: OrbitMobileTokens.canvas).ignoresSafeArea())
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
        .onChange(of: showsAgents, initial: true) { _, shown in model.isAgentsPaneCollapsed = !shown }
        // A request from the address field, a notification or a compact window must reveal its destination.
        .onChange(of: model.isAtAgents, initial: true) { _, requested in
            if requested, !showsAgents {
                withAnimation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion)) {
                    showsAgents = true
                }
            }
        }
    }

    // MARK: - Actions - Leaves

    private func toggleAgents() {
        guard model.offersAgents else { return }
        withAnimation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion)) {
            if showsAgents, model.isAtAgents { model.go(.page, animated: false) }
            showsAgents.toggle()
        }
    }

    private var rightLeaf: some View {
        VersoAgentsDeck(
            model: model, activeStage: model.agentsLeaf, showsPageButton: false,
            deckSwipeProgress: .constant(0)
        )
        .clipped()
        .background(OrbitMobileAskConversation.ground.ignoresSafeArea())
    }

    // MARK: - Actions - Spine

    private var spine: some View {
        LinearGradient(
            colors: [.clear, .black.opacity(0.1), .black.opacity(0.22), .black.opacity(0.08), .clear],
            startPoint: .leading, endPoint: .trailing
        )
        .ignoresSafeArea()
        .overlay {
            Capsule().fill(OrbitMobileTokens.grabberFill).frame(width: 5, height: 46)
                .scaleEffect(y: held == nil ? 1 : 1.3)
                .animation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion), value: held == nil)
        }
        .frame(width: Self.spineWidth)
        .contentShape(.rect.inset(by: -8)).hoverEffect(.highlight).zIndex(1)
        .gesture(drag)
        .simultaneousGesture(TapGesture(count: 2).onEnded { move(to: Self.standardShare) })
        .sensoryFeedback(.alignment, trigger: resets)
        .accessibilityElement().accessibilityLabel(Text("Resize Split Panes"))
        .accessibilityValue(Text("\(Int((shownShare * 100).rounded()))%"))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: move(to: shownShare + 0.05)
            case .decrement: move(to: shownShare - 0.05)
            @unknown default: break
            }
        }
    }

    /// Measured from the window, as the spine moves with the finger.
    private var drag: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .updating($held) { value, held, _ in held = share(after: value) }
            .onEnded {
                let target = share(after: $0)
                if target >= collapseThreshold { toggleAgents() } else { share = clamped(target) }
            }
    }

    private func share(after value: DragGesture.Value) -> Double {
        let distance = layoutDirection == .rightToLeft ? -value.translation.width : value.translation.width
        return clamped(share) + Double(distance / availableWidth)
    }

    private func clamped(_ share: Double) -> Double { min(shares.upperBound, max(shares.lowerBound, share)) }

    private func move(to next: Double) {
        withAnimation(OhmMotion.resolved(OhmMotion.tabs, reduceMotion: reduceMotion)) { share = clamped(next) }
        if next == Self.standardShare { resets += 1 }
    }
}
