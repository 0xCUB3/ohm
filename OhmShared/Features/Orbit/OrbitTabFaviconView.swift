import Dispatch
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
    private static let rgbColorSpace = CGColorSpaceCreateDeviceRGB()
    private static let decodedCostLimit = 8 << 20
    private static let rawCostLimit = 4 << 20
    private static let rawThumbnailPixelSize = 128
    private static let darkMarkLimit = 256
    private static let darkMarkThumbnailSize = 32
    #if os(macOS)
        private static let defaultScale: CGFloat = 2
    #else
        private static let defaultScale: CGFloat = 3
    #endif
    private static var isLoaded = false
    private static var pressureSource: (any DispatchSourceMemoryPressure)?

    // MARK: - Variables

    private let cache = NSCache<CacheKey, OrbitPlatformImage>()
    private let rawCache = NSCache<NSData, OrbitPlatformImage>()
    /// Whether each icon is a dark mark on nothing, which a dark tab swallows, with an LRU access tick.
    private var darkMarks: [BrowserFaviconPayloadIdentity: (isDark: Bool, tick: UInt64)] = [:]
    private var darkMarkTick: UInt64 = 0

    // MARK: - Initializers

    private init() {
        cache.countLimit = 256
        cache.totalCostLimit = Self.decodedCostLimit
        rawCache.countLimit = 256
        rawCache.totalCostLimit = Self.rawCostLimit
        Self.isLoaded = true
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated {
                guard let source = Self.pressureSource,
                    source.data.contains(.warning) || source.data.contains(.critical)
                else { return }
                Self.relieveMemoryPressureIfLoaded()
            }
        }
        Self.pressureSource = source
        source.resume()
    }

    // MARK: - Actions

    /// Drops decoded favicons and lightness cache under warning or critical memory pressure.
    func relieveMemoryPressure() {
        cache.removeAllObjects()
        rawCache.removeAllObjects()
        darkMarks.removeAll()
        darkMarkTick = 0
    }

    /// Relieves memory pressure without instantiating the cache if unused.
    static func relieveMemoryPressureIfLoaded() {
        guard isLoaded else { return }
        shared.relieveMemoryPressure()
    }

    func image(
        for icon: FaviconAssets.Image, targetPoints: CGFloat = 18, scale: CGFloat? = nil
    ) -> OrbitPlatformImage? {
        let pixelSize = max(1, Int(ceil(targetPoints * max(1, scale ?? Self.defaultScale))))
        let key = CacheKey(identity: icon.identity, pixelSize: pixelSize)
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard let (decoded, cgImage) = decodeImage(data: icon.data, targetPixelSize: pixelSize) else {
            return nil
        }
        if darkMarks[icon.identity] == nil, let cgImage {
            setDarkMark(Self.isDarkMark(cgImage), for: icon.identity)
        }
        let cost = cgImage.map { $0.bytesPerRow * $0.height } ?? Self.imageCost(decoded)
        cache.setObject(decoded, forKey: key, cost: cost)
        return decoded
    }

    /// Whether `icon` is a dark mark on nothing, which needs something light
    /// behind it in dark mode, as Safari gives it.
    func isDarkMark(_ icon: FaviconAssets.Image) -> Bool {
        if let known = darkMarks[icon.identity] {
            if known.tick != darkMarkTick {
                darkMarkTick &+= 1
                darkMarks[icon.identity] = (isDark: known.isDark, tick: darkMarkTick)
            }
            return known.isDark
        }
        let isDark = Self.isDarkMark(icon.data)
        setDarkMark(isDark, for: icon.identity)
        return isDark
    }

    private func setDarkMark(_ isDark: Bool, for identity: BrowserFaviconPayloadIdentity) {
        if darkMarks[identity] == nil, darkMarks.count >= Self.darkMarkLimit {
            let ticks = darkMarks.values.map(\.tick).sorted()
            let cutoff = ticks[ticks.count / 2]
            darkMarks = darkMarks.filter { $0.value.tick >= cutoff }
        }
        darkMarkTick &+= 1
        darkMarks[identity] = (isDark: isDark, tick: darkMarkTick)
    }

    private static func isDarkMark(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        let bestIndex = bestFrameIndex(in: source, targetPixelSize: darkMarkThumbnailSize)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: darkMarkThumbnailSize,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, bestIndex, options as CFDictionary) else {
            return false
        }
        return isDarkMark(image)
    }

    private static func isDarkMark(_ image: CGImage) -> Bool {
        let side = 16
        guard
            let context = CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: rgbColorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        var alpha = 0.0
        var light = 0.0
        for start in stride(from: 0, to: side * side * 4, by: 4) {
            alpha += Double(pixels[start + 3])
            light +=
                0.2126 * Double(pixels[start]) + 0.7152 * Double(pixels[start + 1]) + 0.0722 * Double(pixels[start + 2])
        }
        // The colors are multiplied by their alpha, so this is the mark's own lightness.
        return alpha > 0 && alpha < 0.8 * 255 * Double(side * side) && light / alpha < 0.25
    }

    func image(for data: Data) -> OrbitPlatformImage? {
        let key = data as NSData
        if let cached = rawCache.object(forKey: key) {
            return cached
        }
        guard let (decoded, cgImage) = decodeImage(data: data, targetPixelSize: Self.rawThumbnailPixelSize) else {
            return nil
        }
        let cost = cgImage.map { $0.bytesPerRow * $0.height } ?? Self.imageCost(decoded)
        rawCache.setObject(decoded, forKey: key, cost: cost)
        return decoded
    }

    private static func imageCost(_ image: OrbitPlatformImage) -> Int {
        #if os(macOS)
            guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                return Int(image.size.width * image.size.height * 4)
            }
            return cgImage.bytesPerRow * cgImage.height
        #else
            guard let cgImage = image.cgImage else {
                return Int(image.size.width * image.scale * image.size.height * image.scale * 4)
            }
            return cgImage.bytesPerRow * cgImage.height
        #endif
    }

    private func decodeImage(data: Data, targetPixelSize: Int) -> (OrbitPlatformImage, CGImage?)? {
        if let source = CGImageSourceCreateWithData(data as CFData, nil) {
            let bestIndex = Self.bestFrameIndex(in: source, targetPixelSize: targetPixelSize)
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: targetPixelSize,
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, bestIndex, options as CFDictionary) {
                #if os(macOS)
                    let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                    return (image, cgImage)
                #else
                    return (UIImage(cgImage: cgImage), cgImage)
                #endif
            }
        }
        guard let image = OrbitPlatformImage(data: data) else { return nil }
        #if os(macOS)
            let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
            let cgImage = image.cgImage
        #endif
        return (image, cgImage)
    }

    private static func bestFrameIndex(in source: CGImageSource, targetPixelSize: Int) -> Int {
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
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    /// The symbols a tab begins with, which nobody chose: a page's, and the Start Page's, now and before, which a tab
    /// that went from there to a site still has.
    private static let defaultSymbols: Set<String> = ["globe", "star", "flag.fill"]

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
                let image = OrbitFaviconCache.shared.image(for: icon, targetPoints: size, scale: displayScale)
            {
                platformImage(image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
                    .background { if colorScheme == .dark, OrbitFaviconCache.shared.isDarkMark(icon) { Color.white } }
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            } else if let emoji = tab.emojiIcon {
                Text(verbatim: emoji)
                    .font(.system(size: size * 0.78))
            } else if tab.isStartPage {
                Image(systemName: tab.symbol)
                    .font(.system(size: size * 0.84))
                    .foregroundStyle(.secondary)
            } else if tab.nativeView == nil, !tab.symbol.isEmpty, !Self.defaultSymbols.contains(tab.symbol),
                !tab.symbol.hasPrefix(TabIconMode.emojiPrefix)
            {
                Image(systemName: tab.symbol)
                    .font(.system(size: size * 0.68, weight: .medium))
                    .foregroundStyle(.secondary)
            } else if tab.nativeView == nil, let host = tab.address?.host(),
                let name = host.split(separator: ".").first(where: { $0 != "www" })
            {
                OrbitSiteLetterTile(name: String(name), size: size)
                    .task(id: tab.address) {
                        // A page that opens brings its own icon.
                        guard let page = tab.address, (try? await Task.sleep(for: .seconds(1))) != nil else { return }
                        await favicons.fetchIcon(of: tab.id, at: page)
                    }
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
