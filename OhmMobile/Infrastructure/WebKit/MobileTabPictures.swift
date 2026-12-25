import Dispatch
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
    // MARK: - Static Variables

    /// The width in pixels a picture is taken at, which a card zooms from to the whole window.
    private static let capturedWidth: CGFloat = 780
    /// The width it is kept at: that of a card at its sharpest.
    private nonisolated static let keptWidth: CGFloat = 560
    /// Both on a wide window, whose cards are twice as large.
    private nonisolated static let wideWidth: CGFloat = 960
    private static let capacity = 120
    private static let hotCapacity = 2
    private nonisolated static let jpegQuality: CGFloat = 0.82
    private static let decodedCostLimit = 24 * 1024 * 1024
    private static let liveInstances = NSHashTable<MobileTabPictures>.weakObjects()
    private static var pressureSource: (any DispatchSourceMemoryPressure)?

    // MARK: - Types

    private final class DecodedEntry {
        let tabID: UUID
        let image: UIImage
        let cost: Int

        init(tabID: UUID, image: UIImage, cost: Int) {
            self.tabID = tabID
            self.image = image
            self.cost = cost
        }
    }

    private final class DecodedCacheDelegate: NSObject, NSCacheDelegate {
        var onEvict: ((DecodedEntry) -> Void)?

        func cache(_ cache: NSCache<AnyObject, AnyObject>, willEvictObject obj: Any) {
            if let entry = obj as? DecodedEntry { onEvict?(entry) }
        }
    }

    // MARK: - Variables

    /// Bumped when any picture becomes ready so observers reading `subscript` refresh.
    private var revision = 0
    /// The tab whose fresh picture is still being captured.
    private(set) var pendingTabID: UUID?

    /// The last pictures taken, whole and ready to draw.
    @ObservationIgnored private var livePictures: [UUID: UIImage] = [:]
    @ObservationIgnored private var livePictureCosts: [UUID: Int] = [:]
    @ObservationIgnored private var decodedCosts: [UUID: Int] = [:]
    @ObservationIgnored private var encodedPictures: [UUID: Data] = [:]
    @ObservationIgnored private let decodedDelegate = DecodedCacheDelegate()
    @ObservationIgnored private let decodedPictures: NSCache<NSUUID, DecodedEntry> = {
        let cache = NSCache<NSUUID, DecodedEntry>()
        cache.totalCostLimit = decodedCostLimit
        return cache
    }()
    /// How much of each picture's top the status bar covered, as a share of its width.
    @ObservationIgnored private var bands: [UUID: CGFloat] = [:]
    /// Most-recently-used tab IDs, oldest first.
    @ObservationIgnored private var order: [UUID] = []
    @ObservationIgnored private var spaceByTab: [UUID: UUID] = [:]
    @ObservationIgnored private var decodeTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var compressionTasks: [UUID: Task<Void, Never>] = [:]
    /// Counts the times pictures were dropped, so none on its way then is kept.
    @ObservationIgnored private var generation = 0

    private var liveCost: Int { livePictureCosts.values.reduce(0, +) }
    private var decodedCost: Int { decodedCosts.values.reduce(0, +) }

    // MARK: - Initializers

    init() {
        decodedDelegate.onEvict = { [weak self] entry in
            MainActor.assumeIsolated { self?.decodedCosts[entry.tabID] = nil }
        }
        decodedPictures.delegate = decodedDelegate
        Self.liveInstances.add(self)
        Self.startPressureMonitorIfNeeded()
    }

    private static func startPressureMonitorIfNeeded() {
        guard pressureSource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated {
                guard let source = Self.pressureSource else { return }
                let event = source.data
                if event.contains(.critical) {
                    for instance in liveInstances.allObjects { instance.forgetAll() }
                } else if event.contains(.warning) {
                    for instance in liveInstances.allObjects { instance.dropDecoded() }
                }
            }
        }
        pressureSource = source
        source.resume()
    }

    // MARK: - Actions - Reading

    /// The tab's picture, when it can be drawn at once.
    subscript(tabID: UUID) -> UIImage? {
        _ = revision
        return livePictures[tabID] ?? decodedPictures.object(forKey: tabID as NSUUID)?.image
    }

    /// The blank band along the top of the tab's picture, as a share of its width, which its card leaves out.
    func band(of tabID: UUID) -> CGFloat { bands[tabID] ?? 0 }

    /// Whether the tab has a picture that takes decoding first.
    func isKept(_ tabID: UUID) -> Bool { encodedPictures[tabID] != nil }

    /// Decodes the pictures of `tabIDs` off the main thread, before they are on screen.
    func prefetch(_ tabIDs: [UUID]) {
        for tabID in tabIDs {
            guard livePictures[tabID] == nil, decodedPictures.object(forKey: tabID as NSUUID) == nil,
                decodeTasks[tabID] == nil, let data = encodedPictures[tabID]
            else { continue }
            decodeTasks[tabID] = Task { [weak self] in
                let image = await Self.decode(data)
                guard let self, !Task.isCancelled else { return }
                decodeTasks[tabID] = nil
                guard let image else { return }
                keepDecoded(image, for: tabID)
                revision &+= 1
            }
        }
    }

    // MARK: - Actions - Capturing

    /// Captures what `page` currently displays at its exact scroll position.
    func capture(_ page: MobileBrowserPage) {
        let webView = page.webView
        let bounds = webView.bounds
        // A page has no color until it has painted, and a picture of it would be blank.
        guard page.committedNavigationCount > 0, page.underPageColor.map({ $0.cgColor.alpha > 0.5 }) == true,
            let window = webView.window, webView.url != nil, bounds.width > 1, bounds.height > 1
        else { return }
        let configuration = WKSnapshotConfiguration()
        configuration.rect = bounds
        // `snapshotWidth` is in points, so divide desired pixel width by screen scale.
        let width = bounds.width >= 600 ? Self.wideWidth : Self.capturedWidth
        configuration.snapshotWidth = NSNumber(value: Double(width / window.traitCollection.displayScale))
        configuration.afterScreenUpdates = false

        let tabID = page.tabID
        let spaceID = page.spaceID
        let band = webView.obscuredContentInsets.top / bounds.width
        let started = generation
        pendingTabID = tabID
        Task { [weak self] in
            let raw = try? await webView.takeSnapshot(configuration: configuration)
            let image = await raw?.byPreparingForDisplay() ?? raw
            guard let self else { return }
            if let image, generation == started { keep(image, band: band, for: tabID, spaceID: spaceID) }
            if pendingTabID == tabID { pendingTabID = nil }
        }
    }

    // MARK: - Actions - Eviction

    /// Drops every picture belonging to any Space in `spaceIDs`.
    func forget(spaces spaceIDs: Set<UUID>) {
        guard !spaceIDs.isEmpty else { return }
        generation &+= 1
        for (tabID, spaceID) in spaceByTab where spaceIDs.contains(spaceID) { forget(tab: tabID) }
        Self.rebalanceBudget()
        revision &+= 1
    }

    /// Drops a single tab's picture when the tab closes.
    func forget(tab tabID: UUID) {
        decodeTasks.removeValue(forKey: tabID)?.cancel()
        compressionTasks.removeValue(forKey: tabID)?.cancel()
        livePictures[tabID] = nil
        livePictureCosts[tabID] = nil
        encodedPictures[tabID] = nil
        decodedPictures.removeObject(forKey: tabID as NSUUID)
        decodedCosts[tabID] = nil
        spaceByTab[tabID] = nil
        bands[tabID] = nil
        order.removeAll { $0 == tabID }
    }

    /// Drops live and decoded images while keeping compact JPEGs for backgrounding or warning pressure.
    func dropDecoded() {
        generation &+= 1
        pendingTabID = nil
        for task in decodeTasks.values { task.cancel() }
        decodeTasks.removeAll()
        for task in compressionTasks.values { task.cancel() }
        compressionTasks.removeAll()
        livePictures.removeAll()
        livePictureCosts.removeAll()
        decodedPictures.removeAllObjects()
        decodedCosts.removeAll()
        let kept = Set(encodedPictures.keys)
        if kept.count != spaceByTab.count {
            spaceByTab = spaceByTab.filter { kept.contains($0.key) }
            bands = bands.filter { kept.contains($0.key) }
            order.removeAll { !kept.contains($0) }
        }
        Self.rebalanceBudget()
        revision &+= 1
    }

    /// Drops every cached picture on critical memory pressure.
    func forgetAll() {
        generation &+= 1
        pendingTabID = nil
        for task in decodeTasks.values { task.cancel() }
        decodeTasks.removeAll()
        for task in compressionTasks.values { task.cancel() }
        compressionTasks.removeAll()
        livePictures.removeAll()
        livePictureCosts.removeAll()
        encodedPictures.removeAll()
        decodedPictures.removeAllObjects()
        decodedCosts.removeAll()
        spaceByTab.removeAll()
        bands.removeAll()
        order.removeAll()
        Self.rebalanceBudget()
        revision &+= 1
    }

    // MARK: - Actions - Keeping

    private func keep(_ image: UIImage, band: CGFloat, for tabID: UUID, spaceID: UUID) {
        forget(tab: tabID)
        spaceByTab[tabID] = spaceID
        bands[tabID] = band
        livePictures[tabID] = image
        livePictureCosts[tabID] = Self.imageCost(image)
        order.append(tabID)
        if order.count > Self.capacity { forget(tab: order[0]) }
        for cooled in order.dropLast(Self.hotCapacity) { compress(cooled) }
        Self.rebalanceBudget(protecting: tabID)
        revision &+= 1
    }

    private func keepDecoded(_ image: UIImage, for tabID: UUID) {
        let cost = Self.imageCost(image)
        decodedCosts[tabID] = cost
        decodedPictures.setObject(
            DecodedEntry(tabID: tabID, image: image, cost: cost), forKey: tabID as NSUUID, cost: cost)
        Self.rebalanceBudget()
    }

    private static func imageCost(_ image: UIImage) -> Int {
        image.cgImage.map { $0.bytesPerRow * $0.height }
            ?? Int(image.size.width * image.scale * image.size.height * image.scale * 4)
    }

    /// Coordinates the 24 MB decoded + live budget across all open scene instances.
    private static func rebalanceBudget(protecting protectedTabID: UUID? = nil) {
        let instances = liveInstances.allObjects
        guard !instances.isEmpty else { return }
        var totalLive = instances.reduce(0) { $0 + $1.liveCost }
        if totalLive > decodedCostLimit {
            for instance in instances {
                for tabID in instance.order where tabID != protectedTabID && instance.livePictures[tabID] != nil {
                    guard totalLive > decodedCostLimit else { break }
                    totalLive -= instance.livePictureCosts[tabID] ?? 0
                    instance.compress(tabID)
                }
            }
        }
        let decodedBudget = max(0, decodedCostLimit - totalLive)
        let perInstance = decodedBudget / max(1, instances.count)
        for instance in instances {
            instance.decodedPictures.totalCostLimit = perInstance
            if perInstance == 0 {
                instance.decodedPictures.removeAllObjects()
                instance.decodedCosts.removeAll()
            }
        }
    }

    /// Keeps the tab's picture as a card needs it, now that newer ones are hot.
    private func compress(_ tabID: UUID) {
        guard let image = livePictures.removeValue(forKey: tabID) else { return }
        livePictureCosts[tabID] = nil
        keepDecoded(image, for: tabID)
        compressionTasks.removeValue(forKey: tabID)?.cancel()
        let started = generation
        compressionTasks[tabID] = Task { [weak self] in
            let data = await Self.encode(image)
            guard let self, !Task.isCancelled, self.generation == started else { return }
            self.compressionTasks[tabID] = nil
            guard self.spaceByTab[tabID] != nil, self.livePictures[tabID] == nil else { return }
            self.encodedPictures[tabID] = data
        }
    }

    @concurrent private nonisolated static func encode(_ image: UIImage) async -> Data? {
        guard !Task.isCancelled else { return nil }
        let pixels = image.size.width * image.scale
        let width = pixels >= wideWidth ? pixels : min(pixels, keptWidth)
        let size = CGSize(width: width, height: (image.size.height * width / image.size.width).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format)
            .jpegData(withCompressionQuality: jpegQuality) { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }

    @concurrent private nonisolated static func decode(_ data: Data) async -> UIImage? {
        let image = UIImage(data: data)
        return await image?.byPreparingForDisplay() ?? image
    }
}
