import CoreGraphics
import Foundation
import ImageIO
import Vision

/// On-device OCR for bitmap CAPTCHAs and other image text using Apple's Vision framework.
/// Synchronous, no network round-trip.
public enum TextRecognizer {
    /// Recognizes text in PNG/WebP bytes. `normalizedCrop` is a unit-space rect with top-left origin
    /// (`normalizedCrop(cssRect:cssViewportSize:)` converts probe rects) limiting the recognized region.
    public static func recognizeText(in data: Data, normalizedCrop: CGRect? = nil) -> String? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }

        var target = image
        if let crop = normalizedCrop, crop.width > 0, crop.height > 0,
           let cropped = image.cropping(to: pixelRect(for: crop, image: image)), cropped.width > 1, cropped.height > 1 {
            target = cropped
        }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.minimumTextHeight = 0.0

        let handler = VNImageRequestHandler(cgImage: target, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }

        guard let observations = request.results, !observations.isEmpty else {
            return nil
        }
        let lines = observations.compactMap { $0.topCandidates(1).first?.string }
        let joined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? nil : joined
    }

    /// Converts a CSS-pixel rect plus the CSS viewport size into the unit-space crop for `recognizeText`.
    public static func normalizedCrop(cssRect: CGRect, cssViewportSize: CGSize) -> CGRect? {
        guard cssViewportSize.width > 0, cssViewportSize.height > 0,
              cssRect.width > 0, cssRect.height > 0 else {
            return nil
        }
        return CGRect(
            x: min(max(cssRect.origin.x / cssViewportSize.width, 0), 1),
            y: min(max(cssRect.origin.y / cssViewportSize.height, 0), 1),
            width: min(cssRect.width / cssViewportSize.width, 1),
            height: min(cssRect.height / cssViewportSize.height, 1)
        )
    }

    /// Unit-space (top-left origin) rect to image pixel space (bottom-left origin for `CGImage.cropping`).
    static func pixelRect(for crop: CGRect, image: CGImage) -> CGRect {
        let w = CGFloat(image.width)
        let h = CGFloat(image.height)
        let x = min(max(crop.minX * w, 0), w)
        let width = min(crop.width * w, w - x)
        let top = min(max(crop.minY * h, 0), h)
        let height = min(crop.height * h, h - top)
        return CGRect(x: x, y: h - top - height, width: max(width, 0), height: max(height, 0))
    }
}
