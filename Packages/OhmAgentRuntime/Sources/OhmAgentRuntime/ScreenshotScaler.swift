import Foundation
import ImageIO

public enum ScreenshotFormat: String, Sendable, Codable, CaseIterable {
    case png
    case jpeg

    public var mimeType: String { self == .png ? "image/png" : "image/jpeg" }
    var typeIdentifier: CFString { (self == .png ? "public.png" : "public.jpeg") as CFString }
}

extension ScreenshotScaler {
    /// How wide and how tall one picture of a long page is at most, so its text stays readable.
    private static let partSize = (width: 1_280, height: 1_800)

    /// Cuts the picture of a whole page into readable parts, top to bottom, and answers part `number` of them.
    public static func part(_ number: Int, of data: Data) async -> (data: Data, parts: Int) {
        await Task.detached(priority: .utility) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                let whole = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { return (data, 1) }
            let shrink = max(1, Double(whole.width) / Double(partSize.width))
            let height = Int(Double(partSize.height) * shrink)
            let parts = max(1, (whole.height + height - 1) / height)
            let top = min(max(number, 1), parts) - 1
            let output = NSMutableData()
            guard
                let piece = whole.cropping(
                    to: CGRect(x: 0, y: top * height, width: whole.width, height: height)),
                let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil)
            else { return (data, 1) }
            CGImageDestinationAddImage(destination, piece, nil)
            return CGImageDestinationFinalize(destination) ? (output as Data, parts) : (data, 1)
        }.value
    }
}

/// Hardware-accelerated off-main-thread screenshot downscaler sized for vision model context budgets.
public enum ScreenshotScaler {
    /// Downscales to `maxDimension` and re-encodes as `format` (JPEG is several times smaller for agents).
    /// Bytes that can't be decoded come back untouched, labeled PNG.
    public static func encode(
        _ data: Data,
        maxDimension: Int = 1280,
        format: ScreenshotFormat,
        jpegQuality: Double = 0.8
    ) async -> (data: Data, format: ScreenshotFormat) {
        guard maxDimension > 0, !data.isEmpty else { return (data, .png) }
        return await Task.detached(priority: .utility) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
                let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
            else {
                return (data, .png)
            }
            if format == .png, max(width, height) <= maxDimension {
                return (data, .png)
            }

            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: min(maxDimension, max(width, height)),
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                max(image.width, image.height) > 0
            else {
                return (data, .png)
            }

            let output = NSMutableData()
            guard
                let destination = CGImageDestinationCreateWithData(
                    output as CFMutableData, format.typeIdentifier, 1, nil)
            else {
                return (data, .png)
            }
            let properties: [CFString: Any] =
                format == .jpeg ? [kCGImageDestinationLossyCompressionQuality: jpegQuality] : [:]
            CGImageDestinationAddImage(destination, image, properties as CFDictionary)
            guard CGImageDestinationFinalize(destination) else {
                return (data, .png)
            }
            return (output as Data, format)
        }.value
    }
}
