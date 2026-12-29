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
    private static let costLimit = 24 * 1024 * 1024
    private static var work = ImageWork()
    private static let liveInstances = NSHashTable<MobileTabPictures>.weakObjects()
    private static var pressureSource: (any DispatchSourceMemoryPressure)?
    private static var memoryPressureActive = false

    // MARK: - Types

    private struct ImageWork {
        var workers = 0
        var reserved = 0

        // gdp: law Worker cap: result implies workers < 2
        // gdp: law Reserved bytes fit: result implies reserved + cost <= limit
        func canStart(cost: Int, limit: Int) -> Bool {
            return workers < 2 && reserved + cost <= limit
        }
    }

    /// A replacement gets a new identity. Work finishing for a closed tab,
    /// a locked Space or an earlier snapshot cannot publish into its successor.
    @MainActor
    @Observable
    fileprivate final class Picture {
        let spaceID: UUID
        let band: CGFloat
        let cardSize: CGSize
        var revision = 0
        @ObservationIgnored var image: UIImage?
        @ObservationIgnored var jpeg: Data?
        @ObservationIgnored var task: Task<Void, Never>?

        var cost: Int { (image.map(MobileTabPictures.imageCost) ?? 0) + (jpeg?.count ?? 0) }

        init(spaceID: UUID, band: CGFloat, image: UIImage, cardSize: CGSize) {
            self.spaceID = spaceID
            self.band = band
            self.image = image
            self.cardSize = cardSize
        }
    }

    // MARK: - Variables

    @ObservationIgnored private(set) var pendingTabID: UUID?
    @ObservationIgnored private var pictures: [UUID: Picture] = [:]
    private var membershipVersion = 0
    @ObservationIgnored private var order: [UUID] = []
    /// Queued work holds IDs only. New requests from visible cells go first.
    @ObservationIgnored private var wanted: [UUID] = []
    @ObservationIgnored private var captures: [UUID: (space: UUID, request: UUID)] = [:]

    var isUnderMemoryPressure: Bool { Self.memoryPressureActive }

    // MARK: - Initializers

    init() {
        Self.liveInstances.add(self)
        Self.startPressureMonitorIfNeeded()
    }

    private static func startPressureMonitorIfNeeded() {
        guard pressureSource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical, .normal], queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated {
                guard let source = Self.pressureSource else { return }
                let event = source.data
                if event.contains(.critical) {
                    memoryPressureActive = true
                    for instance in liveInstances.allObjects { instance.forgetAll() }
                } else if event.contains(.warning) {
                    memoryPressureActive = true
                    for instance in liveInstances.allObjects { instance.dropDecoded() }
                } else if event.contains(.normal) {
                    memoryPressureActive = false
                    for instance in liveInstances.allObjects { instance.resumeAfterPressure() }
                    startWork()
                }
            }
        }
        pressureSource = source
        source.resume()
    }

    // MARK: - Actions - Reading

    /// The tab's picture, when it can be drawn at once.
    subscript(tabID: UUID) -> UIImage? {
        guard let picture = pictures[tabID] else {
            _ = membershipVersion
            return nil
        }
        _ = picture.revision
        return picture.image
    }

    /// The blank band along the top of the tab's picture, as a share of its width, which its card leaves out.
    func band(of tabID: UUID) -> CGFloat { pictures[tabID]?.band ?? 0 }

    func isKept(_ tabID: UUID) -> Bool { pictures[tabID]?.jpeg != nil }

    func prefetch(_ tabIDs: [UUID]) {
        guard !Self.memoryPressureActive else { return }
        for id in tabIDs.reversed() {
            guard let picture = pictures[id], picture.image == nil, picture.jpeg != nil,
                picture.task?.isCancelled != false
            else { continue }
            wanted.removeAll { $0 == id }
            wanted.append(id)
        }
        Self.startWork()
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
        let size = CGSize(width: width, height: (width * bounds.height / bounds.width).rounded(.up))
        // WebKit's snapshot and the display-ready copy can overlap.
        let reservation = Self.bitmapCost(size) * 2
        guard captures[tabID] == nil, Self.makeRoom(for: reservation) else { return }
        Self.work.reserved += reservation
        let request = UUID()
        captures[tabID] = (spaceID, request)
        pendingTabID = tabID
        Task { [weak self] in
            let raw = try? await webView.takeSnapshot(configuration: configuration)
            let image = await raw?.byPreparingForDisplay() ?? raw
            Self.work.reserved -= reservation
            defer { Self.startWork() }
            guard let self, captures[tabID]?.request == request else { return }
            captures[tabID] = nil
            if pendingTabID == tabID { pendingTabID = nil }
            if let image { keep(image, band: band, for: tabID, spaceID: spaceID) }
        }
    }

    // MARK: - Actions - Eviction

    func forget(spaces spaceIDs: Set<UUID>) {
        guard !spaceIDs.isEmpty else { return }
        for (id, capture) in captures where spaceIDs.contains(capture.space) { forget(tab: id) }
        for (id, picture) in pictures where spaceIDs.contains(picture.spaceID) { forget(tab: id) }
    }

    func forget(tab tabID: UUID) {
        captures[tabID] = nil
        if pendingTabID == tabID { pendingTabID = nil }
        evict(tabID)
    }

    /// Evicting an older picture must not invalidate a fresh capture.
    private func evict(_ tabID: UUID) {
        if let removed = pictures.removeValue(forKey: tabID) {
            removed.task?.cancel()
            removed.revision &+= 1
            membershipVersion &+= 1
        }
        order.removeAll { $0 == tabID }
        wanted.removeAll { $0 == tabID }
    }

    /// A warning keeps only compressed pictures. A cancelled worker stays
    /// charged until its renderer actually returns.
    func dropDecoded() {
        captures.removeAll()
        pendingTabID = nil
        wanted.removeAll()
        for (id, picture) in pictures {
            if picture.jpeg == nil {
                forget(tab: id)
            } else {
                let hadDecoded = picture.image != nil
                picture.task?.cancel()
                picture.image = nil
                if hadDecoded { picture.revision &+= 1 }
            }
        }
    }

    /// Prompts visible views to request decodes again once memory pressure clears.
    private func resumeAfterPressure() {
        for picture in pictures.values where picture.jpeg != nil && picture.image == nil {
            picture.revision &+= 1
        }
    }

    func forgetAll() {
        captures.removeAll()
        pendingTabID = nil
        let hadPictures = !pictures.isEmpty
        for picture in pictures.values {
            picture.task?.cancel()
            picture.revision &+= 1
        }
        pictures.removeAll()
        order.removeAll()
        wanted.removeAll()
        if hadPictures { membershipVersion &+= 1 }
    }

    // MARK: - Actions - Keeping

    private func keep(_ image: UIImage, band: CGFloat, for tabID: UUID, spaceID: UUID) {
        let hadExisting = pictures[tabID] != nil
        evict(tabID)
        guard Self.makeRoom(for: Self.imageCost(image)) else { return }
        let pixels = image.size.width * image.scale
        let width = pixels >= Self.wideWidth ? pixels : min(pixels, Self.keptWidth)
        let size = CGSize(width: width, height: (image.size.height * width / image.size.width).rounded())
        pictures[tabID] = Picture(spaceID: spaceID, band: band, image: image, cardSize: size)
        order.append(tabID)
        if !hadExisting { membershipVersion &+= 1 }
        if order.count > Self.capacity { evict(order[0]) }
    }

    private static func imageCost(_ image: UIImage) -> Int {
        image.cgImage.map { $0.bytesPerRow * $0.height }
            ?? Int(image.size.width * image.scale * image.size.height * image.scale * 4)
    }

    /// Allow for aligned rows when reserving a standard-range bitmap.
    private static func bitmapCost(_ size: CGSize) -> Int {
        ((Int(size.width) * 4 + 63) / 64) * 64 * Int(size.height)
    }

    /// The 24 MiB is shared by all scenes. Work owns its input until it
    /// returns, even when the scene or picture has already disappeared.
    private static func makeRoom(for bytes: Int, keeping kept: Picture? = nil) -> Bool {
        let scenes = liveInstances.allObjects
        var excess = work.reserved + bytes - costLimit
        guard excess <= 0 else { return false }
        for scene in scenes {
            for picture in scene.pictures.values where picture.task == nil { excess += picture.cost }
        }
        if excess <= 0 { return true }
        // Discard reproducible bitmaps before losing any tab's last picture.
        for scene in scenes {
            for id in scene.order {
                guard let picture = scene.pictures[id], picture !== kept, picture.task == nil,
                    picture.jpeg != nil, let image = picture.image
                else { continue }
                excess -= imageCost(image)
                picture.image = nil
                picture.revision &+= 1
                if excess <= 0 { return true }
            }
        }
        for scene in scenes {
            for id in scene.order {
                guard let picture = scene.pictures[id], picture !== kept, picture.task == nil else { continue }
                excess -= picture.cost
                scene.evict(id)
                if excess <= 0 { return true }
            }
        }
        return false
    }

    // MARK: - Actions - Image work

    private static func startWork() {
        guard !memoryPressureActive else { return }
        for scene in liveInstances.allObjects {
            while true {
                if let id = scene.wanted.last {
                    guard scene.start(id) else { break }
                    scene.wanted.removeAll { $0 == id }
                } else if let id = scene.order.dropLast(hotCapacity).first(where: {
                    guard let picture = scene.pictures[$0] else { return false }
                    return picture.jpeg == nil && picture.task == nil
                }) {
                    guard scene.start(id) else { break }
                } else {
                    break
                }
            }
        }
    }

    private func start(_ id: UUID) -> Bool {
        guard let picture = pictures[id] else { return true }
        guard picture.task == nil else { return false }
        // Compression holds the renderer and its JPEG output. A decode
        // holds the JPEG and needs a single display bitmap.
        let extra = Self.bitmapCost(picture.cardSize) * (picture.jpeg == nil ? 2 : 1)
        let reservation = picture.cost + extra
        guard reservation <= Self.costLimit else {
            evict(id)
            return true
        }
        guard
            Self.work.canStart(cost: reservation, limit: Self.costLimit),
            Self.makeRoom(for: extra, keeping: picture)
        else { return false }
        Self.work.reserved += reservation
        Self.work.workers += 1
        picture.task = Task { [weak self] in
            let image: UIImage?
            let jpeg: Data?
            if let data = picture.jpeg {
                image = await Self.decode(data)
                jpeg = data
            } else if let source = picture.image {
                image = source
                jpeg = await Self.encode(source, size: picture.cardSize)
            } else {
                image = nil
                jpeg = nil
            }
            Self.work.reserved -= reservation
            Self.work.workers -= 1
            defer { Self.startWork() }
            picture.task = nil
            guard let self, pictures[id] === picture, !Task.isCancelled else { return }
            guard let image, let jpeg else { return evict(id) }
            let imageChanged = picture.image !== image
            picture.jpeg = jpeg
            picture.image = image
            if !Self.makeRoom(for: 0, keeping: picture) {
                picture.image = nil
                if !Self.makeRoom(for: 0, keeping: picture) { return evict(id) }
                picture.revision &+= 1
            } else if imageChanged {
                picture.revision &+= 1
            }
        }
        return true
    }

    @concurrent private nonisolated static func encode(_ image: UIImage, size: CGSize) async -> Data? {
        guard !Task.isCancelled else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.preferredRange = .standard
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
