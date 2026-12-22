import ImageIO
import SwiftUI

#if os(macOS)
    typealias OrbitPlatformImage = NSImage
#else
    typealias OrbitPlatformImage = UIImage
#endif

// MARK: - Shared Favicon Cache & Renderer

/// Shared `NSCache` decoding favicon bytes from `FaviconAssets` via `ImageIO`
/// at the target pixel size and keyed by `BrowserFaviconPayloadIdentity`.
@MainActor
final class OrbitFaviconCache {
    // MARK: - Types

    private final class CacheKey: NSObject {
        let identity: BrowserFaviconPayloadIdentity
        let pixelSize: Int

        init(identity: BrowserFaviconPayloadIdentity, pixelSize: Int) {
            self.identity = identity
            self.pixelSize = pixelSize
        }

        override var hash: Int {
            var hasher = Hasher()
            hasher.combine(identity)
            hasher.combine(pixelSize)
            return hasher.finalize()
        }

        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? CacheKey else { return false }
            return pixelSize == other.pixelSize && identity == other.identity
        }
    }

    // MARK: - Static Variables

    static let shared = OrbitFaviconCache()

    // MARK: - Variables

    private let cache = NSCache<CacheKey, OrbitPlatformImage>()
    private let rawCache = NSCache<NSData, OrbitPlatformImage>()

    // MARK: - Initializers

    private init() {
        cache.countLimit = 256
        rawCache.countLimit = 256
    }

    // MARK: - Actions

    func image(for icon: FaviconAssets.Image, targetPoints: CGFloat = 18) -> OrbitPlatformImage? {
        let pixelSize = max(1, Int(ceil(targetPoints * 3)))
        let key = CacheKey(identity: icon.identity, pixelSize: pixelSize)
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard let decoded = decodeImage(data: icon.data, targetPixelSize: pixelSize) else {
            return nil
        }
        cache.setObject(decoded, forKey: key)
        return decoded
    }

    func image(for data: Data) -> OrbitPlatformImage? {
        let key = data as NSData
        if let cached = rawCache.object(forKey: key) {
            return cached
        }
        guard let decoded = OrbitPlatformImage(data: data) else { return nil }
        rawCache.setObject(decoded, forKey: key)
        return decoded
    }

    private func decodeImage(data: Data, targetPixelSize: Int) -> OrbitPlatformImage? {
        if let source = CGImageSourceCreateWithData(data as CFData, nil) {
            let bestIndex = bestFrameIndex(in: source, targetPixelSize: targetPixelSize)
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: targetPixelSize,
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, bestIndex, options as CFDictionary) {
                #if os(macOS)
                    return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                #else
                    return UIImage(cgImage: cgImage)
                #endif
            }
        }
        return OrbitPlatformImage(data: data)
    }

    private func bestFrameIndex(in source: CGImageSource, targetPixelSize: Int) -> Int {
        let count = CGImageSourceGetCount(source)
        guard count > 1 else { return 0 }

        var bestAtOrAboveIndex: Int?
        var bestAtOrAboveSize = Int.max
        var largestIndex = 0
        var largestSize = -1

        for index in 0..<count {
            guard
                let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            else { continue }
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
            let maxDimension = max(width, height)

            if maxDimension >= targetPixelSize && maxDimension < bestAtOrAboveSize {
                bestAtOrAboveSize = maxDimension
                bestAtOrAboveIndex = index
            }
            if maxDimension > largestSize {
                largestSize = maxDimension
                largestIndex = index
            }
        }

        return bestAtOrAboveIndex ?? largestIndex
    }
}

/// Crisp rounded-square favicon slot with quiet loading / Ask-running progress ring support.
struct OrbitTabFaviconView: View {
    // MARK: - Variables

    let tab: TabStateModel
    let favicons: FaviconAssets
    var size: CGFloat = 18
    var cornerRadius: CGFloat = 4
    var isLoading: Bool = false

    private var fallbackSymbol: String {
        switch tab.nativeView {
        case .ask?:
            #if os(macOS)
                return "circle.inset.filled"
            #else
                return "sparkles"
            #endif
        case .settings?:
            return "gearshape"
        case .gettingStarted?:
            return "compass.drawing"
        default:
            return "globe"
        }
    }

    // MARK: - Body

    var body: some View {
        ZStack {
            if isLoading {
                OrbitQuietProgressRing(size: min(14, size - 2))
            } else if let icon = favicons.icon(of: tab.id),
                let image = OrbitFaviconCache.shared.image(for: icon, targetPoints: size)
            {
                platformImage(image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            } else if let emoji = tab.emojiIcon {
                Text(verbatim: emoji)
                    .font(.system(size: size * 0.78))
            } else if tab.isStartPage {
                Image(systemName: tab.symbol)
                    .font(.system(size: size * 0.84))
                    .foregroundStyle(.secondary)
            } else if tab.nativeView == nil, !tab.symbol.isEmpty, tab.symbol != "globe",
                !tab.symbol.hasPrefix(TabIconMode.emojiPrefix)
            {
                Image(systemName: tab.symbol)
                    .font(.system(size: size * 0.68, weight: .medium))
                    .foregroundStyle(.secondary)
            } else if tab.nativeView == nil, let host = tab.address?.host(),
                let name = host.split(separator: ".").first(where: { $0 != "www" })
            {
                OrbitSiteLetterTile(name: String(name), size: size)
            } else {
                Image(systemName: fallbackSymbol)
                    .font(.system(size: size * 0.68, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    // MARK: - Actions

    private func platformImage(_ image: OrbitPlatformImage) -> Image {
        #if os(macOS)
            Image(nsImage: image)
        #else
            Image(uiImage: image)
        #endif
    }
}

/// Quiet minimal progress ring rendered inside the favicon slot while a page
/// loads or an Ask tab is running. Reduce Motion shows a calm static arc.
struct OrbitQuietProgressRing: View {
    // MARK: - Variables

    var size: CGFloat = 14
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isSpinning = false

    // MARK: - Body

    var body: some View {
        ZStack {
            Circle()
                .stroke(.primary.opacity(0.1), lineWidth: 1.5)
            // The tail fades out behind the head.
            Circle()
                .trim(from: 0.05, to: 0.72)
                .stroke(
                    AngularGradient(
                        colors: [.primary.opacity(0), .primary.opacity(0.7)], center: .center,
                        startAngle: .degrees(18), endAngle: .degrees(259)),
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round)
                )
                .rotationEffect(.degrees(isSpinning ? 360 : 0))
        }
        .frame(width: size, height: size)
        .onAppear(perform: updateSpin)
        .onChange(of: reduceMotion) { _, _ in updateSpin() }
    }

    // MARK: - Actions

    private func updateSpin() {
        if reduceMotion {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { isSpinning = false }
        } else {
            withAnimation(.linear(duration: 0.85).repeatForever(autoreverses: false)) {
                isSpinning = true
            }
        }
    }
}
