import CoreGraphics

/// The part of a window a cropped picture shows, in the picture's whole pixels and in window points.
public struct ComputerCrop: Sendable, Equatable {
    // MARK: - Variables

    public let pixels: CGRect
    /// Measured from the window's top-left corner, and exactly what `pixels` cover.
    public let region: CGRect

    // MARK: - Initializers

    /// Keeps `region`, in window points from the window's top-left corner, to what the window has. Nil when that is
    /// nothing.
    public init?(_ region: CGRect, window: CGSize, image: CGSize) {
        guard window.width > 0, window.height > 0 else { return nil }
        let (sx, sy) = (image.width / window.width, image.height / window.height)
        let inside = region.intersection(CGRect(origin: .zero, size: window))
        guard !inside.isNull, inside.width >= 1, inside.height >= 1 else { return nil }
        let pixels = CGRect(
            x: inside.minX * sx, y: inside.minY * sy, width: inside.width * sx, height: inside.height * sy
        ).integral.intersection(CGRect(origin: .zero, size: image))
        guard !pixels.isNull, pixels.width >= 1, pixels.height >= 1 else { return nil }
        self.pixels = pixels
        self.region = CGRect(
            x: pixels.minX / sx, y: pixels.minY / sy, width: pixels.width / sx, height: pixels.height / sy)
    }

    // MARK: - Actions

    /// Says why `region` shows nothing of a window of `size`, whatever numbers it was given.
    public static func refusal(of region: CGRect, in size: CGSize) -> String {
        let sides = [region.origin.x, region.origin.y, region.size.width, region.size.height]
            .map { ComputerStateError.plain($0) }.joined(separator: ", ")
        let window = "\(ComputerStateError.plain(size.width))x\(ComputerStateError.plain(size.height))"
        return
            "Region \(sides) is outside the \(window) window. `region` is in window points from the window's top-left corner."
    }
}
