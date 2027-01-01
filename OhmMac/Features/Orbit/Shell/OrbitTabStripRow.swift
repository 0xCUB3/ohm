import CoreGraphics

/// The pins or the tabs of a strip, one after another.
struct OrbitTabStripRow: Equatable {
    // MARK: - Variables

    let start: CGFloat
    /// Each one's length, the dragged one's among them.
    let lengths: [CGFloat]
    let spacing: CGFloat
    /// The dragged one, while its place is here.
    let lifted: Int?
    /// The places a dragged tab can take here, or nil where it can take none.
    let places: ClosedRange<Int>?

    var isEmptyOfOthers: Bool { lengths.count == (lifted == nil ? 0 : 1) }
    /// Where the others end once they close the dragged one's gap.
    var endOfOthers: CGFloat {
        lengths.enumerated().reduce(start) { $1.offset == lifted ? $0 : $0 + $1.element + spacing }
    }

    // MARK: - Actions - Places

    func start(of index: Int) -> CGFloat {
        lengths.prefix(index).reduce(start) { $0 + $1 + spacing }
    }

    /// The place of a dragged tab that starts at `leading`. Each of the others is measured with the gap closed, so they
    /// part just as the tab's nearer edge crosses their middle, whichever way it comes and however long each is.
    func index(at leading: CGFloat) -> Int? {
        guard let places else { return nil }
        var index = 0
        var edge = start
        for (offset, length) in lengths.enumerated() where offset != lifted {
            guard edge + length / 2 < leading else { break }
            index += 1
            edge += length + spacing
        }
        return max(places.lowerBound, min(index, places.upperBound))
    }
}
