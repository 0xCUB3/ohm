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

    fileprivate enum Mark: Sendable {
        case original
        case darkColor
        case darkMonochrome
    }

    private final class CacheKey: NSObject {
        enum Source: Hashable {
            case icon(BrowserFaviconPayloadIdentity)
            case raw(Data)
        }

        let source: Source
        let pixelSize: Int

        init(_ source: Source, pixelSize: Int) {
            self.source = source
            self.pixelSize = pixelSize
        }

        override var hash: Int { source.hashValue ^ pixelSize }

        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? CacheKey else { return false }
            return pixelSize == other.pixelSize && source == other.source
        }
    }

    /// Each row observes only its current key. A reused row never receives
    /// the result of a previous request directly.
    @Observable
    @MainActor
    fileprivate final class Thumbnail {
        var image: OrbitPlatformImage?
        @ObservationIgnored var mark = Mark.original
        @ObservationIgnored var redraws: [@MainActor () -> Void] = []
    }

    // MARK: - Static Variables

    static let shared = OrbitFaviconCache()
    private nonisolated static let rgbColorSpace = CGColorSpaceCreateDeviceRGB()
    private static let decodedCostLimit = 8 << 20
    private static let rawCostLimit = 4 << 20
    private static let rawThumbnailPixelSize = 128
    private static let darkMarkLimit = 256
    #if os(macOS)
        private static let defaultScale: CGFloat = 2
    #else
        private static let defaultScale: CGFloat = 3
    #endif
    private static var isLoaded = false
    private static var pressureSource: (any DispatchSourceMemoryPressure)?

    // MARK: - Variables

    private let cache = NSCache<CacheKey, Thumbnail>()
    private let rawCache = NSCache<CacheKey, Thumbnail>()
    private var pending: [CacheKey: Thumbnail] = [:]
    /// Whether each icon is a dark mark on nothing, which a dark tab swallows, with an LRU access tick.
    private var darkMarks: [BrowserFaviconPayloadIdentity: (mark: Mark, tick: UInt64)] = [:]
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
        // Pending thumbnails still own their observers and redraw callbacks until decoding finishes.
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
        for icon: FaviconAssets.Image, targetPoints: CGFloat = 18, scale: CGFloat? = nil,
        onReady: (@MainActor () -> Void)? = nil
    ) -> OrbitPlatformImage? {
        let pixelSize = max(1, Int(ceil(targetPoints * max(1, scale ?? Self.defaultScale))))
        let key = CacheKey(.icon(icon.identity), pixelSize: pixelSize)
        return image(for: key, data: icon.data, in: cache, onReady: onReady)
    }

    func image(for data: Data) -> OrbitPlatformImage? {
        let key = CacheKey(.raw(data), pixelSize: Self.rawThumbnailPixelSize)
        return image(for: key, data: data, in: rawCache)
    }

    private func image(
        for key: CacheKey, data: Data, in store: NSCache<CacheKey, Thumbnail>,
        onReady: (@MainActor () -> Void)? = nil
    ) -> OrbitPlatformImage? {
        if let hit = store.object(forKey: key) {
            if case .icon(let identity) = key.source, darkMarks[identity] == nil {
                setDarkMark(hit.mark, for: identity)
            }
            return hit.image
        }
        if let request = pending[key] {
            if let onReady { request.redraws.append(onReady) }
            return request.image
        }
        let request = Thumbnail()
        if let onReady { request.redraws.append(onReady) }
        pending[key] = request
        Task {
            let result = await Self.decode(data, pixelSize: key.pixelSize)
            pending[key] = nil
            var cost = 0
            if case .raw = key.source { cost += data.count }
            if let (image, mark) = result {
                request.mark = mark
                if case .icon(let identity) = key.source { setDarkMark(mark, for: identity) }
                cost += image.bytesPerRow * image.height
                #if os(macOS)
                    request.image = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
                #else
                    request.image = UIImage(cgImage: image)
                #endif
            }
            store.setObject(request, forKey: key, cost: cost)
            if request.image != nil { for redraw in request.redraws { redraw() } }
            request.redraws.removeAll()
        }
        return request.image
    }

    /// Whether `icon` is a dark mark on nothing, which needs something light
    /// behind it in dark mode, as Safari gives it.
    func isDarkMark(_ icon: FaviconAssets.Image) -> Bool { mark(for: icon) != .original }

    fileprivate func mark(for icon: FaviconAssets.Image) -> Mark {
        if let known = darkMarks[icon.identity] {
            if known.tick != darkMarkTick {
                darkMarkTick &+= 1
                darkMarks[icon.identity] = (mark: known.mark, tick: darkMarkTick)
            }
            return known.mark
        }
        return .original
    }

    private func setDarkMark(_ mark: Mark, for identity: BrowserFaviconPayloadIdentity) {
        if darkMarks[identity] == nil, darkMarks.count >= Self.darkMarkLimit {
            let ticks = darkMarks.values.map(\.tick).sorted()
            let cutoff = ticks[ticks.count / 2]
            darkMarks = darkMarks.filter { $0.value.tick >= cutoff }
        }
        darkMarkTick &+= 1
        darkMarks[identity] = (mark: mark, tick: darkMarkTick)
    }

    private nonisolated static func mark(of image: CGImage) -> Mark {
        let side = 16
        guard
            let context = CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: rgbColorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return .original }
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return .original }
        var alpha = 0.0
        var light = 0.0
        var color = 0.0
        for start in stride(from: 0, to: side * side * 4, by: 4) {
            alpha += Double(pixels[start + 3])
            let (r, g, b) = (pixels[start], pixels[start + 1], pixels[start + 2])
            color += Double(max(r, g, b) - min(r, g, b))
            light +=
                0.2126 * Double(r) + 0.7152 * Double(g) + 0.0722 * Double(b)
        }
        // The colors are multiplied by their alpha, so this is the mark's own lightness.
        guard alpha > 0, alpha < 0.8 * 255 * Double(side * side), light / alpha < 0.25 else { return .original }
        return color / alpha < 0.08 ? .darkMonochrome : .darkColor
    }

    @concurrent private nonisolated static func decode(_ data: Data, pixelSize: Int) async -> (CGImage, Mark)? {
        guard let image = decodeImage(data: data, targetPixelSize: pixelSize) else { return nil }
        return (image, mark(of: image))
    }

    private nonisolated static func decodeImage(data: Data, targetPixelSize: Int) -> CGImage? {
        if let source = CGImageSourceCreateWithData(data as CFData, nil) {
            let bestIndex = Self.bestFrameIndex(in: source, targetPixelSize: targetPixelSize)
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: targetPixelSize,
            ]
            if let image = CGImageSourceCreateThumbnailAtIndex(source, bestIndex, options as CFDictionary) {
                return image
            }
        }
        #if os(macOS)
            return NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
            return UIImage(data: data)?.preparingForDisplay()?.cgImage
        #endif
    }

    private nonisolated static func bestFrameIndex(in source: CGImageSource, targetPixelSize: Int) -> Int {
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
    var isPinned = false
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
                let mark = colorScheme == .dark ? OrbitFaviconCache.shared.mark(for: icon) : .original
                let template = isPinned && mark == .darkMonochrome
                platformImage(image)
                    .renderingMode(template ? .template : .original)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
                    .foregroundStyle(.primary)
                    .background { if mark != .original && !template { Color.white } }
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
                        guard favicons.icon(of: tab.id) == nil, let page = tab.address,
                            (try? await Task.sleep(for: .seconds(1))) != nil
                        else { return }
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
