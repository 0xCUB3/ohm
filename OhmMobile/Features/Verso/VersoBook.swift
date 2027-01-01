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
    /// Where a finger has the spine.
    @GestureState private var held: Double?
    @State private var width: CGFloat = 0
    @State private var resets = 0

    private var isOpen: Bool { model.offersAgents }
    /// How far the spine goes either way. Where both leaves would be too narrow, they are even.
    private var shares: ClosedRange<Double> {
        let least = Double(Self.leastWidth / max(1, width))
        return least < 0.5 ? least...(1 - least) : 0.5...0.5
    }
    private var shownShare: Double { clamped(held ?? share) }

    /// What the right leaf shows: the run or the list the person turned to, and under a page the run about it.
    private var leaf: VersoStage {
        switch model.stage {
        case .agents, .chat: model.stage
        case .web, .tabs, .drive: model.pageRunID.map(VersoStage.chat) ?? .agents
        }
    }

    // MARK: - Body

    var body: some View {
        HStack(spacing: 0) {
            OrbitIPadShellView(
                model: model, transientBrowsing: transientBrowsing,
                hasActiveDownloads: !model.selectedUtilityDownloads.isEmpty, isComposing: isComposing,
                privateBrowsing: privateBrowsing
            )
            .equatable()
            .frame(maxWidth: .infinity)
            .overlay(alignment: .bottom) { VersoApprovalLip(model: model).padding(18) }
            if isOpen {
                spine
                rightLeaf.frame(width: max(0, (width - Self.spineWidth) * (1 - shownShare)))
            }
        }
        .background(Color(uiColor: OrbitMobileTokens.canvas).ignoresSafeArea())
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
    }

    // MARK: - Actions - Leaves

    private var rightLeaf: some View {
        Group {
            if case .chat(let run) = leaf {
                VersoChatView(model: model, run: run, showsPageButton: false)
            } else {
                VersoAgentsView(model: model)
            }
        }
        .background(OrbitMobileAskConversation.ground.ignoresSafeArea())
        .clipped()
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
            .updating($held) { value, held, _ in held = clamped(share(after: value)) }
            .onEnded { share = clamped(share(after: $0)) }
    }

    private func share(after value: DragGesture.Value) -> Double {
        let distance = layoutDirection == .rightToLeft ? -value.translation.width : value.translation.width
        return clamped(share) + Double(distance / max(1, width))
    }

    private func clamped(_ share: Double) -> Double { min(shares.upperBound, max(shares.lowerBound, share)) }

    private func move(to next: Double) {
        withAnimation(OhmMotion.resolved(OhmMotion.tabs, reduceMotion: reduceMotion)) { share = clamped(next) }
        if next == Self.standardShare { resets += 1 }
    }
}
