import CoreGraphics

extension CGFloat {
    // MARK: - Variables

    /// This page zoom as the person reads it, such as "125%".
    var pageZoomPercentage: String {
        "\(Int((self * 100).rounded()))%"
    }

    // MARK: - Actions - Comparing

    /// Whether this page zoom and `other` are the same level once rounding is set aside.
    func matchesPageZoom(_ other: CGFloat) -> Bool {
        abs(self - other) <= PageZoomStep.tolerance
    }
}
