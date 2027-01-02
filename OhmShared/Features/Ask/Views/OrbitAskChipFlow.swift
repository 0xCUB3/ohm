import SwiftUI

/// Wraps a message field's chips onto as many lines as they need, while keeping each within the field's width.
struct OrbitAskChipFlow: Layout {
    // MARK: - Types

    struct MaxWidthKey: LayoutValueKey {
        static let defaultValue: CGFloat = .infinity
    }

    // MARK: - Variables

    var spacing: CGFloat = 6

    // MARK: - Actions

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let extent = layout(subviews: subviews, width: proposal.width ?? .infinity, origin: nil)
        return CGSize(width: proposal.width ?? extent.width, height: extent.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        _ = layout(subviews: subviews, width: bounds.width, origin: bounds.origin)
    }

    private func layout(subviews: Subviews, width: CGFloat, origin: CGPoint?) -> CGSize {
        var (place, rowHeight, maxX, maxY) = (CGPoint.zero, CGFloat.zero, CGFloat.zero, CGFloat.zero)
        for subview in subviews {
            let chipLimit = min(width, subview[MaxWidthKey.self])
            let ideal = subview.sizeThatFits(.unspecified)
            let size =
                chipLimit.isFinite && ideal.width > chipLimit
                ? subview.sizeThatFits(ProposedViewSize(width: chipLimit, height: nil)) : ideal
            let clampedWidth = chipLimit.isFinite ? min(size.width, chipLimit) : size.width
            if place.x > 0, place.x + clampedWidth > width + 0.5 {
                (place, rowHeight) = (CGPoint(x: 0, y: place.y + rowHeight + spacing), 0)
            }
            let frameSize = CGSize(width: clampedWidth, height: size.height)
            if let origin {
                subview.place(
                    at: CGPoint(x: origin.x + place.x, y: origin.y + place.y),
                    proposal: ProposedViewSize(frameSize))
            }
            (maxX, maxY) = (max(maxX, place.x + frameSize.width), max(maxY, place.y + frameSize.height))
            (place.x, rowHeight) = (place.x + frameSize.width + spacing, max(rowHeight, frameSize.height))
        }
        return CGSize(width: maxX, height: maxY)
    }
}
