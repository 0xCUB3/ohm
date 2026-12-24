import ImageIO
import Observation
import UIKit
import WebKit

/// Sharp, memory-modest page pictures for the tab overview.
///
/// Pictures stay in memory only and are dropped whenever their Space locks or
/// the system warns on memory. Active captures stay hot as decoded images for
/// instant transitions; older tabs compress to JPEG in the background and
/// decode off the main thread on prefetch so 60+ tabs scroll without drops.
@Observable
@MainActor
final class MobileTabPictures {
    // MARK: - Types

    private struct EncodedPicture: Sendable {
        let data: Data
        let pixelSize: CGSize
        let spaceID: UUID
    }

    private struct LivePicture {
        let image: UIImage
        let spaceID: UUID
    }

    private final class DecodedEntry {
        let image: UIImage
        let spaceID: UUID

        init(image: UIImage, spaceID: UUID) {
            self.image = image
            self.spaceID = spaceID
        }
    }

    // MARK: - Static Variables

    /// Pixel width for card pictures: sharp at 3x on iPhone (~177pt * 3 = 531px)
    /// and crisp at 2x on iPad cards without wasting memory.
    private nonisolated static let cardPixelWidth: CGFloat = 560
    /// Pixel width for active/iPad captures that zoom directly into full screen.
    private nonisolated static let fullPixelWidth: CGFloat = 780
    private static let capacity = 120
    private static let hotCapacity = 6
    private nonisolated static let jpegQuality: CGFloat = 0.82
    private static let decodedCostLimit = 48 * 1024 * 1024

    // MARK: - Variables

    /// Bumped when any picture becomes ready so observers reading `subscript` refresh.
    private(set) var revision = 0
    /// The tab whose fresh picture is still being captured.
    private(set) var pendingTabID: UUID?
    /// The tab zooming out of its card while its live page finishes warming.
    var landingTabID: UUID?

    @ObservationIgnored private var livePictures: [UUID: LivePicture] = [:]
    @ObservationIgnored private var encodedPictures: [UUID: EncodedPicture] = [:]
    @ObservationIgnored private let decodedCache: NSCache<NSUUID, DecodedEntry> = {
        let cache = NSCache<NSUUID, DecodedEntry>()
        cache.totalCostLimit = decodedCostLimit
        return cache
    }()
    /// Most-recently-used tab IDs, oldest first.
    @ObservationIgnored private var order: [UUID] = []
    @ObservationIgnored private var hotOrder: [UUID] = []
    @ObservationIgnored private var spaceByTab: [UUID: UUID] = [:]
    @ObservationIgnored private var decodeTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var generation = 0
    /// Direct callback for UIKit cells so they update without waiting on SwiftUI observation.
    @ObservationIgnored var onPictureReady: ((UUID, UIImage) -> Void)?

    // MARK: - Actions - Reading

    /// Returns a ready-to-draw image synchronously without decoding on the main thread.
    subscript(tabID: UUID) -> UIImage? {
        _ = revision
        if let live = livePictures[tabID]?.image { return live }
        return decodedCache.object(forKey: tabID as NSUUID)?.image
    }

    /// Returns whether a picture exists (hot, decoded, or compressed in memory).
    func hasPicture(for tabID: UUID) -> Bool {
        livePictures[tabID] != nil || decodedCache.object(forKey: tabID as NSUUID) != nil
            || encodedPictures[tabID] != nil
    }

    /// Fetches a picture immediately if decoded, or decodes it off the main thread.
    func loadPicture(for tabID: UUID) -> UIImage? {
        if let live = livePictures[tabID]?.image { return live }
        if let cached = decodedCache.object(forKey: tabID as NSUUID)?.image { return cached }
        prefetch([tabID])
        return nil
    }

    /// Decodes compressed pictures off the main thread ahead of scrolling.
    func prefetch(_ tabIDs: [UUID]) {
        let currentGeneration = generation
        for tabID in tabIDs {
            if livePictures[tabID] != nil || decodedCache.object(forKey: tabID as NSUUID) != nil { continue }
            guard decodeTasks[tabID] == nil, let encoded = encodedPictures[tabID] else { continue }
            let data = encoded.data
            let spaceID = encoded.spaceID
            let task = Task.detached(priority: .userInitiated) { [weak self] () -> Void in
                guard let image = Self.decodeForDisplay(data: data) else {
                    await MainActor.run {
                        self?.decodeTasks[tabID] = nil
                    }
                    return
                }
                let cost = Self.imageCost(image)
                await MainActor.run {
                    guard let self else { return }
                    self.decodeTasks[tabID] = nil
                    guard self.generation == currentGeneration, self.spaceByTab[tabID] == spaceID else { return }
                    self.decodedCache.setObject(
                        DecodedEntry(image: image, spaceID: spaceID), forKey: tabID as NSUUID, cost: cost)
                    self.revision &+= 1
                    self.onPictureReady?(tabID, image)
                }
            }
            decodeTasks[tabID] = task
        }
    }

    func cancelPrefetch(_ tabIDs: [UUID]) {
        for tabID in tabIDs {
            decodeTasks.removeValue(forKey: tabID)?.cancel()
        }
    }

    // MARK: - Actions - Capturing

    /// Captures what `page` currently displays at its exact scroll position.
    func capture(_ page: MobileBrowserPage, completion: (@MainActor (UIImage?) -> Void)? = nil) {
        guard canPicture(page) else {
            completion?(nil)
            return
        }
        let webView = page.webView
        let bounds = webView.bounds
        let scale = max(2, webView.window?.windowScene?.screen.scale ?? 3)
        let targetPixels =
            bounds.width >= 600
            ? Self.fullPixelWidth : max(Self.cardPixelWidth, min(Self.fullPixelWidth, bounds.width * 2))
        let configuration = WKSnapshotConfiguration()
        configuration.rect = bounds
        // `snapshotWidth` is in points, so divide desired pixel width by screen scale.
        configuration.snapshotWidth = NSNumber(value: Double(targetPixels / scale))
        configuration.afterScreenUpdates = false

        let tabID = page.tabID
        let spaceID = page.spaceID
        let currentGeneration = generation
        pendingTabID = tabID

        Task { @MainActor [weak self] in
            let raw = try? await webView.takeSnapshot(configuration: configuration)
            guard let self else {
                completion?(nil)
                return
            }
            guard let raw, self.generation == currentGeneration else {
                if self.pendingTabID == tabID { self.pendingTabID = nil }
                completion?(nil)
                return
            }
            let prepared = await raw.byPreparingForDisplay() ?? raw
            guard self.generation == currentGeneration else {
                if self.pendingTabID == tabID { self.pendingTabID = nil }
                completion?(nil)
                return
            }
            self.keepLive(prepared, for: tabID, spaceID: spaceID)
            if self.pendingTabID == tabID { self.pendingTabID = nil }
            completion?(prepared)
        }
    }

    /// Marks `page` as awaiting a fresh capture so an old picture does not flash.
    func expect(_ page: MobileBrowserPage?) {
        pendingTabID = page.flatMap { canPicture($0) ? $0.tabID : nil }
    }

    /// Seeds a pre-captured image immediately (for example when closing a tab or
    /// starting an overview transition).
    func store(_ image: UIImage, for tabID: UUID, spaceID: UUID) {
        keepLive(image, for: tabID, spaceID: spaceID)
    }

    private func canPicture(_ page: MobileBrowserPage) -> Bool {
        page.committedNavigationCount > 0 && page.webView.window != nil && page.webView.bounds.width > 1
            && page.webView.bounds.height > 1 && page.webView.url != nil
    }

    // MARK: - Actions - Eviction

    /// Drops every picture belonging to any Space in `spaceIDs`.
    func forget(spaces spaceIDs: Set<UUID>) {
        guard !spaceIDs.isEmpty else { return }
        generation &+= 1
        let removed = spaceByTab.compactMap { tabID, spaceID in spaceIDs.contains(spaceID) ? tabID : nil }
        for tabID in removed {
            removeEntry(for: tabID)
        }
        revision &+= 1
    }

    /// Drops a single tab's picture when the tab closes.
    func forget(tab tabID: UUID) {
        removeEntry(for: tabID)
    }

    /// Drops every cached picture on memory pressure.
    func forgetAll() {
        generation &+= 1
        for task in decodeTasks.values { task.cancel() }
        decodeTasks.removeAll()
        livePictures.removeAll()
        encodedPictures.removeAll()
        decodedCache.removeAllObjects()
        order.removeAll()
        hotOrder.removeAll()
        spaceByTab.removeAll()
        revision &+= 1
    }

    private func removeEntry(for tabID: UUID) {
        decodeTasks.removeValue(forKey: tabID)?.cancel()
        livePictures.removeValue(forKey: tabID)
        encodedPictures.removeValue(forKey: tabID)
        decodedCache.removeObject(forKey: tabID as NSUUID)
        spaceByTab.removeValue(forKey: tabID)
        order.removeAll { $0 == tabID }
        hotOrder.removeAll { $0 == tabID }
    }

    private func keepLive(_ image: UIImage, for tabID: UUID, spaceID: UUID) {
        decodeTasks.removeValue(forKey: tabID)?.cancel()
        spaceByTab[tabID] = spaceID
        livePictures[tabID] = LivePicture(image: image, spaceID: spaceID)
        decodedCache.setObject(
            DecodedEntry(image: image, spaceID: spaceID), forKey: tabID as NSUUID, cost: Self.imageCost(image))

        order.removeAll { $0 == tabID }
        order.append(tabID)
        hotOrder.removeAll { $0 == tabID }
        hotOrder.append(tabID)

        while order.count > Self.capacity {
            removeEntry(for: order.removeFirst())
        }
        while hotOrder.count > Self.hotCapacity {
            let demotedID = hotOrder.removeFirst()
            demoteToCompressed(demotedID)
        }
        revision &+= 1
        onPictureReady?(tabID, image)
    }

    private func demoteToCompressed(_ tabID: UUID) {
        guard let live = livePictures.removeValue(forKey: tabID) else { return }
        let currentGeneration = generation
        let image = live.image
        let spaceID = live.spaceID
        Task.detached(priority: .utility) { [weak self] () -> Void in
            let encoded = Self.compress(image: image, maxPixelWidth: Self.cardPixelWidth)
            guard let encoded else { return }
            await MainActor.run {
                guard let self, self.generation == currentGeneration, self.spaceByTab[tabID] == spaceID,
                    self.livePictures[tabID] == nil
                else { return }
                self.encodedPictures[tabID] = EncodedPicture(
                    data: encoded.data, pixelSize: encoded.pixelSize, spaceID: spaceID)
            }
        }
    }

    // MARK: - Actions - Encoding Helpers

    private static nonisolated func compress(
        image: UIImage, maxPixelWidth: CGFloat
    ) -> (data: Data, pixelSize: CGSize)? {
        guard let cgImage = image.cgImage else {
            guard let data = image.jpegData(compressionQuality: jpegQuality) else { return nil }
            return (data, CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale))
        }
        let srcW = CGFloat(cgImage.width)
        let srcH = CGFloat(cgImage.height)
        guard srcW > 0, srcH > 0 else { return nil }

        let targetImage: UIImage
        let outSize: CGSize
        if srcW > maxPixelWidth {
            let ratio = maxPixelWidth / srcW
            outSize = CGSize(width: maxPixelWidth.rounded(), height: max(1, (srcH * ratio).rounded()))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let renderer = UIGraphicsImageRenderer(size: outSize, format: format)
            targetImage = renderer.image { _ in
                image.draw(in: CGRect(origin: .zero, size: outSize))
            }
        } else {
            outSize = CGSize(width: srcW, height: srcH)
            targetImage = image
        }
        guard let data = targetImage.jpegData(compressionQuality: jpegQuality) else { return nil }
        return (data, outSize)
    }

    private static nonisolated func decodeForDisplay(data: Data) -> UIImage? {
        guard let image = UIImage(data: data, scale: 1) else { return nil }
        return image.preparingForDisplay() ?? image
    }

    private static nonisolated func imageCost(_ image: UIImage) -> Int {
        guard let cg = image.cgImage else {
            return Int(image.size.width * image.scale * image.size.height * image.scale * 4)
        }
        return cg.bytesPerRow * cg.height
    }
}
