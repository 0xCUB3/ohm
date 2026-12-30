import SwiftUI

/// Places horizontal strip subviews using pre-resolved widths computed once per input change.
struct OrbitTabStripLayout: Layout {
    // MARK: - Static Variables

    static let spacing: CGFloat = 1

    // MARK: - Variables

    let widths: [CGFloat]
    let minimumWidth: CGFloat
    let height: CGFloat

    // MARK: - Actions - Sizing

    /// Every tab's width: an even share of the strip, but never less than the tab's own minimum, which the others make
    /// room for. Where the minimums alone need more than there is, the strip scrolls.
    /// - Parameter selectedMinimum: The least the selected tab takes, as it has the address in the compact strip.
    static func itemWidths(
        entryMemberCounts: [Int], availableWidth: CGFloat, minimumWidth: CGFloat, splitMemberMinimumWidth: CGFloat,
        heldCount: Int?, selectedMinimum: CGFloat, selectedIndex: Int?
    ) -> [CGFloat] {
        let minimums = entryMemberCounts.enumerated().map { index, members in
            max(
                minimumWidth, index == selectedIndex ? selectedMinimum : 0,
                members > 1 ? CGFloat(members) * splitMemberMinimumWidth + CGFloat(members - 1) : 0)
        }
        var room = availableWidth - CGFloat(max(0, minimums.count - 1)) * spacing
        var sharers = CGFloat(max(minimums.count, heldCount ?? 0))
        for minimum in minimums.sorted(by: >) {
            guard minimum > room / sharers else { break }
            room -= minimum
            sharers -= 1
            if sharers == 0 { break }
        }
        let share = sharers > 0 ? room / sharers : 0
        return minimums.map { max($0, share) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let totalWidth = widths.reduce(0, +) + CGFloat(max(0, subviews.count - 1)) * Self.spacing
        return CGSize(width: totalWidth, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (index, subview) in subviews.enumerated() {
            let width = index < widths.count ? widths[index] : minimumWidth
            subview.place(
                at: CGPoint(x: x, y: bounds.midY), anchor: .leading,
                proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width + Self.spacing
        }
    }
}
