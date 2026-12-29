import AppKit

/// Reads the color along the top of a page as it is drawn, whatever draws it,
/// so a compact toolbar can blend into it. A site shows its last color as
/// soon as its page arrives, and the first paint corrects it.
@MainActor
final class BrowserTopColorSampler {
    // MARK: - Types

    /// Cached top color entry; stores `nil` for sites with no uniform color.
    private final class Entry {
        let color: NSColor?
        let sampledAt: ContinuousClock.Instant
        init(_ color: NSColor?, sampledAt: ContinuousClock.Instant = .now) {
            self.color = color
            self.sampledAt = sampledAt
        }
    }

    // MARK: - Static Variables

    /// How many places across the page are compared.
    private static let samples = 16
    /// How much a channel may differ between them, of 255, and still count as one color.
    private static let tolerance = 10
    /// A page settles this long after it finishes loading or moves within itself.
    private static let settling: Duration = .milliseconds(250)
    /// How long a sampled host color stays fresh enough to skip another GPU snapshot readback.
    private static let freshWindow: Duration = .seconds(30)
    /// The last color of each site a page of this launch showed. Never saved,
    /// and automatically purged by the OS under memory pressure.
    private static let colors: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = 200
        return cache
    }()

    // MARK: - Variables

    private weak var page: BrowserPage?
    private var sampling: Task<Void, Never>?
    private var sampledHost: String?

    // MARK: - Initializers

    init(page: BrowserPage) { self.page = page }

    deinit { sampling?.cancel() }

    // MARK: - Actions - Navigation

    /// A new navigation started, so any pending read for the previous page is stale.
    func cancel() {
        sampling?.cancel()
        sampling = nil
    }

    /// A new document arrived, which has drawn nothing yet.
    func committed() {
        cancel()
        sampledHost = nil
        guard let site, let entry = Self.colors.object(forKey: site as NSString) else { return }
        receive(entry.color)
    }

    /// The document drew for the first time.
    func painted() {
        if useThemeColorIfAvailable() { return }
        sample(after: .zero)
    }

    /// The document finished loading, or moved within itself.
    func settled() {
        if useThemeColorIfAvailable() { return }
        if let site, site == sampledHost, Self.colors.object(forKey: site as NSString) != nil {
            return
        }
        sample(after: Self.settling)
    }

    // MARK: - Actions - Sampling

    private func useThemeColorIfAvailable() -> Bool {
        guard let themeColor = page?.themeColor else { return false }
        if let site { sampledHost = site }
        receive(themeColor)
        return true
    }

    private func sample(after delay: Duration) {
        sampling?.cancel()
        sampling = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self, let page = self.page,
                let window = page.nativeView.window, window.occlusionState.contains(.visible),
                !page.nativeView.isHiddenOrHasHiddenAncestor,
                (page.nativeView as? BrowserDesktopWebView)?.isBackSwiping != true,
                page.nativeView.bounds.width > 1
            else { return }
            if self.useThemeColorIfAvailable() { return }
            if let site = self.site, site == self.sampledHost,
                let entry = Self.colors.object(forKey: site as NSString),
                entry.sampledAt.duration(to: .now) < Self.freshWindow
            {
                self.receive(entry.color)
                return
            }
            let top = CGRect(x: 0, y: 0, width: page.nativeView.bounds.width, height: 1)
            let image = await withCheckedContinuation { done in
                page.takePicture(area: top, width: CGFloat(Self.samples)) { done.resume(returning: $0) }
            }
            guard !Task.isCancelled, let image else { return }
            let color = Self.color(of: image)
            if let site = self.site {
                Self.colors.setObject(Entry(color), forKey: site as NSString)
                self.sampledHost = site
            }
            self.receive(color)
        }
    }

    /// The site whose color is remembered. Private pages leave none behind.
    private var site: String? {
        guard let page, !page.isPrivateBrowsing else { return nil }
        return page.pageEngine.currentURL?.host()
    }

    private func receive(_ color: NSColor?) {
        page?.sampledTopColor = color
        page?.hasSampledTop = true
    }

    /// The color most of `image` shows from side to side, whatever small thing sits on it, or nil when
    /// no color does.
    private static func color(of image: NSImage) -> NSColor? {
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
            let space = CGColorSpace(name: CGColorSpace.sRGB)
        else { return nil }
        var pixels = [UInt8](repeating: 0, count: samples * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes in
            guard
                let context = CGContext(
                    data: bytes.baseAddress, width: samples, height: 1, bitsPerComponent: 8, bytesPerRow: samples * 4,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.interpolationQuality = .none
            context.draw(source, in: CGRect(x: 0, y: 0, width: samples, height: 1))
            return true
        }
        guard drawn else { return nil }
        let colors = (0..<samples).map { place in (0..<4).map { Int(pixels[place * 4 + $0]) } }
        func matches(_ color: [Int]) -> Int {
            colors.count { zip($0, color).allSatisfy { abs($0 - $1) <= tolerance } }
        }
        guard let most = colors.max(by: { matches($0) < matches($1) }), matches(most) > samples / 2, most[3] == 255
        else { return nil }
        let channels = most.map { CGFloat($0) / 255 }
        return NSColor(srgbRed: channels[0], green: channels[1], blue: channels[2], alpha: 1)
    }
}
