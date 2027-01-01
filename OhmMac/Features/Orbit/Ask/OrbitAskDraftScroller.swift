import SwiftUI

/// Scrolls what the next prompt goes with: brings what was added or selected into view, and fades each edge past which
/// there is more.
struct OrbitAskDraftScroller<Content: View>: View {
    // MARK: - Types

    /// How far what is out of view goes past each edge, up to the length of the fade.
    private struct Overflow: Equatable {
        var leading: CGFloat = 0
        var trailing: CGFloat = 0
    }

    // MARK: - Variables

    let axis: Axis
    /// What is shown, in order, by the `id` each view in `content` has.
    let ids: [String]
    let selectedID: String?
    let fadeLength: CGFloat
    @ViewBuilder let content: Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var overflow = Overflow()

    // MARK: - Body

    var body: some View {
        // The axis never changes, so neither does which fade it is.
        if axis == .horizontal {
            scroller.orbitScrollEdgeFade(leading: overflow.leading, trailing: overflow.trailing)
        } else {
            scroller.orbitScrollEdgeFade(top: overflow.leading, bottom: overflow.trailing)
        }
    }

    // MARK: - Actions - Subviews

    private var scroller: some View {
        let isHorizontal = axis == .horizontal
        return ScrollViewReader { proxy in
            ScrollView(isHorizontal ? .horizontal : .vertical) {
                // Fills that blend with the glass behind the composer turn black under the fade's mask.
                content.environment(\.backgroundMaterial, nil)
            }
            .scrollBounceBehavior(.basedOnSize, axes: isHorizontal ? .horizontal : .vertical)
            .defaultScrollAnchor(isHorizontal ? .trailing : .bottom, for: .initialOffset)
            .onScrollGeometryChange(for: Overflow.self) { geometry in
                // The visible rectangle starts elsewhere right to left while everything fits, but the offset doesn't.
                let (whole, room, offset) = (geometry.contentSize, geometry.containerSize, geometry.contentOffset)
                let hidden = isHorizontal ? whole.width - room.width : whole.height - room.height
                guard hidden > 0.5 else { return Overflow() }
                let before = isHorizontal ? offset.x : offset.y
                return Overflow(
                    leading: min(max(0, before), fadeLength), trailing: min(max(0, hidden - before), fadeLength))
            } action: {
                overflow = $1
            }
            .onChange(of: ids) { old, new in
                guard new.count > old.count, let added = new.last(where: { !old.contains($0) }) else { return }
                show(added, with: OhmMotion.chrome, in: proxy)
            }
            .onChange(of: selectedID) { _, id in
                guard let id, ids.contains(id) else { return }
                show(id, with: OhmMotion.micro, in: proxy)
            }
        }
    }

    // MARK: - Actions

    private func show(_ id: String, with motion: Animation, in proxy: ScrollViewProxy) {
        withAnimation(OhmMotion.resolved(motion, reduceMotion: reduceMotion)) { proxy.scrollTo(id, anchor: .center) }
    }
}
