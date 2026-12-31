import ImageIO
import UniformTypeIdentifiers

/// How large a picture file is once decoded, and how much of it the picture viewer can hold.
struct OrbitMobilePictureExtent: Equatable {
    // MARK: - Static Variables

    /// The most pixels a decoded picture takes, 48 MB, and the longest side a phone still draws in one piece.
    static let maxPixels: CGFloat = 12_000_000
    static let maxSide: CGFloat = 16_000
    /// The most pixels one frame of an animation takes, as ImageIO holds a few at full size, and all of them together.
    private static let maxFramePixels: CGFloat = 4_000_000
    private static let maxAnimationPixels: CGFloat = 1_000_000_000

    // MARK: - Variables

    let size: CGSize
    /// How many frames an animated GIF plays, and 1 for every other picture.
    var frameCount = 1

    private var pixels: CGFloat { size.width * size.height }

    /// The longest side to decode at. The budget covers the area, so a tall screenshot keeps a readable width.
    var decodedSide: Int {
        let shrink = min(1, (Self.maxPixels / pixels).squareRoot())
        return max(1, Int(min(max(size.width, size.height) * shrink, Self.maxSide)))
    }
    /// Whether it plays. A larger animation shows its first frame, decoded within the budget like any picture.
    var animates: Bool {
        frameCount > 1 && pixels <= Self.maxFramePixels && pixels * CGFloat(frameCount) <= Self.maxAnimationPixels
    }

    // MARK: - Initializers

    init(size: CGSize, frameCount: Int = 1) {
        self.size = size
        self.frameCount = frameCount
    }

    init?(_ source: CGImageSource) {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Double,
            let height = properties[kCGImagePropertyPixelHeight] as? Double, width >= 1, height >= 1
        else { return nil }
        let isGIF = CGImageSourceGetType(source) as String? == UTType.gif.identifier
        self.init(size: CGSize(width: width, height: height), frameCount: isGIF ? CGImageSourceGetCount(source) : 1)
    }
}
