import SwiftUI

/// A title on one line that fades out where its room ends. It is drawn whole at every width, so a tab that grows
/// or shrinks moves its title without cutting it off again, which would blend the old and the new letters.
struct OrbitFadingTitle: View {
    // MARK: - Types

    /// Takes the title's own width, or the room there is.
    private struct Room: Layout {
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let ideal = subviews.first?.sizeThatFits(.unspecified) ?? .zero
            return CGSize(width: min(ideal.width, max(0, proposal.width ?? ideal.width)), height: ideal.height)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(at: bounds.origin, proposal: .unspecified)
        }
    }

    // MARK: - Static Variables

    private static let fade: CGFloat = 18

    // MARK: - Variables

    let text: String
    @State private var textWidth: CGFloat = 0

    // MARK: - Body

    var body: some View {
        Room {
            Text(verbatim: text).lineLimit(1)
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.width
                } action: {
                    textWidth = $0
                }
        }
        .mask {
            GeometryReader { proxy in
                let width = max(1, proxy.size.width)
                LinearGradient(
                    stops: [
                        .init(color: .black, location: max(0, 1 - Self.fade / width)),
                        .init(color: .black.opacity(1 - min(1, max(0, textWidth - width) / Self.fade)), location: 1),
                    ], startPoint: .leading, endPoint: .trailing)
            }
        }
    }
}
