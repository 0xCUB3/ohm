import CoreGraphics
import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers

/// One visual in one chat: live while near the screen, a picture while it isn't.
@MainActor
@Observable
final class OrbitAskVisualModel {
    // MARK: - Types

    enum Phase: Equatable {
        case waiting
        case ready
        case failed(OrbitAskVisualFailure)
    }

    /// Cached visual metadata and PNG-encoded snapshot (decoded bitmaps are ~50x larger).
    private final class Record {
        var heights: [Int: CGFloat] = [:]
        var isDrawing = false
        var state: OrbitAskVisualState?
        var picture: Data?
        var pictureScheme = ""
    }

    // MARK: - Static Variables

    private static let records: NSCache<NSString, Record> = {
        let cache = NSCache<NSString, Record>()
        cache.countLimit = 200
        cache.totalCostLimit = 24 << 20
        return cache
    }()
    private static var recordKeys: Set<String> = []
    private static let restTime = Duration.seconds(1)
    private static let glideTime = Duration.seconds(0.35)
    private static let narrowest: CGFloat = 160

    // MARK: - Variables

    private(set) var phase = Phase.waiting
    private(set) var height: CGFloat?
    /// The live page, once requested. Shown when `isLive`.
    private(set) var page: OrbitAskVisualDocument?
    private(set) var isLive = false
    /// Last rendered snapshot, shown until the page is live.
    private(set) var picture: CGImage?
    /// Whether the visual holds a single SVG that can be saved as one.
    private(set) var isDrawing = false
    var isVisible: Bool { isNear }

    @ObservationIgnored var glides = true
    /// Called when the visual resizes while its top is above the viewport, so content below stays anchored.
    @ObservationIgnored var onGrowAbove: () -> Void = {}
    @ObservationIgnored var onState: ((String, OrbitAskVisualState) -> Void)?
    @ObservationIgnored var onRequest: (@MainActor (OrbitAskVisualRequest) -> Void)?
    @ObservationIgnored private var drawing: OrbitAskVisualDrawing?
    @ObservationIgnored private var record: Record?
    @ObservationIgnored private var width: CGFloat = 0
    @ObservationIgnored private var isNear = false
    @ObservationIgnored private var isCut = false
    @ObservationIgnored private var isRendering = false
    @ObservationIgnored private var restarts = 0
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var rest: Task<Void, Never>?
    @ObservationIgnored private var glide: Task<Void, Never>?

    // MARK: - Actions - Showing

    /// Drops cached PNG snapshots on `.warning` (preserving layout heights/state) and everything on `.critical`.
    static func relieveMemoryPressure(_ level: MemoryPressureLevel = .critical) {
        if level == .critical {
            records.removeAllObjects()
            recordKeys.removeAll()
            return
        }
        for key in Array(recordKeys) {
            guard let record = records.object(forKey: key as NSString) else {
                recordKeys.remove(key)
                continue
            }
            if record.picture != nil {
                record.picture = nil
                record.pictureScheme = ""
                records.setObject(record, forKey: key as NSString, cost: 0)
            }
        }
    }

    /// Sets what to draw; an unchanged visual keeps its page and only updates its theme.
    func set(_ next: OrbitAskVisualDrawing) {
        let isSame =
            drawing?.turnID == next.turnID && drawing?.block == next.block && drawing?.hasMoments == next.hasMoments
        let isRestyled = drawing?.theme != next.theme
        let continues = isLive && isNear && next.block.isComplete && drawing?.turnID == next.turnID
        drawing = next
        guard !isSame else {
            if isRestyled { if isLive { page?.apply(next.theme) } else { showPicture() } }
            return
        }
        work?.cancel()
        glide?.cancel()
        if let page, !continues {
            // Clearing without detaching keeps the SwiftUI view identity while returning the page when off-screen.
            if isNear && next.block.isComplete {
                page.clear(detaching: false)
                isLive = false
            } else {
                release(page)
            }
        }
        let key = next.key as NSString
        if let existing = Self.records.object(forKey: key) {
            record = existing
        } else {
            let made = Record()
            made.state = next.state
            Self.records.setObject(made, forKey: key)
            if Self.recordKeys.count > 250 {
                Self.recordKeys = Self.recordKeys.filter { Self.records.object(forKey: $0 as NSString) != nil }
            }
            Self.recordKeys.insert(next.key)
            record = made
        }
        isDrawing = record?.isDrawing ?? false
        if !continues {
            height = knownHeight
            phase = height == nil ? .waiting : .ready
            showPicture()
        }
        drawIfNear(replacing: true)
    }

    /// Updates visibility, width, and whether the visual starts above the viewport.
    func moved(isNear: Bool, isCut: Bool = false, width: CGFloat) {
        self.isCut = isCut
        if width != self.width {
            self.width = width
            if !isLive, let known = knownHeight { height = known }
        }
        guard isNear != self.isNear else {
            if page == nil { drawIfNear() }
            return
        }
        self.isNear = isNear
        rest?.cancel()
        if isNear {
            showPicture()
            drawIfNear()
        } else {
            rest = Task { [weak self] in
                try? await Task.sleep(for: Self.restTime)
                if !Task.isCancelled { await self?.putAway() }
            }
        }
    }

    func wake() { if page == nil { drawIfNear() } else { OrbitAskVisualPool.shared.touch(self) } }

    func retry() {
        restarts = 0
        phase = .waiting
        drawIfNear()
    }

    private func drawIfNear(replacing: Bool = false) {
        if case .failed = phase { return }
        guard isNear, width >= Self.narrowest, replacing || page == nil, let drawing, drawing.block.isComplete
        else { return }
        let page = page ?? OrbitAskVisualPool.shared.page(for: self)
        self.page = page
        page.onSize = { [weak self] size in
            // Until the visual shows, its placeholder keeps its room.
            if self?.isLive == true, self?.isRendering == false { self?.measured(size) }
        }
        page.onState = { [weak self, weak page] state in
            guard let self, self.page === page, self.record?.state != state else { return }
            self.record?.state = state
            self.onState?(drawing.block.key, state)
        }
        page.onRequest = { [weak self] in self?.onRequest?($0) }
        page.onStop = { [weak self] in self?.stopped() }
        if page.webView.superview == nil {
            page.webView.frame.size = CGSize(width: width, height: height ?? drawing.block.reservedHeight)
        }
        draw(in: page)
    }

    private func draw(in page: OrbitAskVisualDocument) {
        guard var drawing else { return }
        drawing.state = record?.state
        isRendering = true
        work = Task { [weak self] in
            do {
                let drawn = try await page.draw(drawing)
                guard !Task.isCancelled, let self, self.page === page else { return }
                self.isRendering = false
                self.measured(drawn.size, from: self.height ?? drawing.block.reservedHeight)
                self.isDrawing = drawn.isDrawing
                self.record?.isDrawing = drawn.isDrawing
                if self.drawing?.theme != drawing.theme, let theme = self.drawing?.theme { page.apply(theme) }
                self.isLive = true
                self.phase = .ready
                self.picture = nil
            } catch {
                if !Task.isCancelled { self?.fail((error as? OrbitAskVisualFailure) ?? .stopped, in: page) }
            }
        }
    }

    /// Accepts the measured size unless the chat has changed width since layout began.
    private func measured(_ size: CGSize, from placeholder: CGFloat? = nil) {
        guard abs(size.width - width) < 2 else { return }
        record?.heights[Int(width.rounded())] = size.height
        glide?.cancel()
        if let placeholder {
            if glides, abs(placeholder - size.height) > 2 {
                glide(from: placeholder, to: size.height)
            } else {
                settle(at: size.height)
            }
        } else if height != size.height {
            height = size.height
        }
    }

    /// Steps height gradually so a bottom-pinned scroll view doesn't jump to the final size at once.
    private func glide(from start: CGFloat, to end: CGFloat) {
        height = start
        let clock = ContinuousClock()
        let began = clock.now
        glide = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(8))
                guard let self, !Task.isCancelled else { return }
                let share = min(1, (clock.now - began) / Self.glideTime)
                let rem = 1 - share
                let eased = (start + (end - start) * (1 - rem * rem * rem)).rounded()
                self.settle(at: share == 1 ? end : eased)
                if share == 1 { return }
            }
        }
    }

    private func settle(at next: CGFloat) {
        guard next != height else { return }
        if isCut { onGrowAbove() }
        height = next
    }

    private var knownHeight: CGFloat? {
        record?.heights.min { abs(CGFloat($0.key) - width) < abs(CGFloat($1.key) - width) }?.value
    }

    private func fail(_ failure: OrbitAskVisualFailure, in page: OrbitAskVisualDocument) {
        guard self.page === page else { return }
        phase = .failed(failure)
        release(page)
    }

    /// Retries once after a web content process termination before reporting failure.
    private func stopped() {
        guard let page else { return }
        isLive = false
        restarts += 1
        if restarts > 1 { fail(.stopped, in: page) } else { draw(in: page) }
    }

    // MARK: - Actions - Resting

    /// Saves the visual's control state (and optional snapshot), then releases its page back to the pool.
    func putAway(storingPicture: Bool = true) async {
        guard let page, let record, let drawing else { return }
        guard isLive, !isRendering else {
            work?.cancel()
            return release(page)
        }
        async let state = page.state()
        let look = storingPicture ? await page.picture() : nil
        let saved = await state
        guard self.page === page, self.record === record else { return }
        if let saved, saved != record.state {
            record.state = saved
            onState?(drawing.block.key, saved)
        }
        if storingPicture, let look {
            let encoded = await Self.encoded(look)
            record.picture = encoded
            record.pictureScheme = drawing.theme.scheme
            Self.records.setObject(record, forKey: drawing.key as NSString, cost: encoded?.count ?? 0)
            Self.recordKeys.insert(drawing.key)
        } else if !storingPicture {
            picture = nil
        }
        guard self.page === page, self.record === record else { return }
        if storingPicture, isNear { picture = look }
        release(page)
    }

    private func release(_ page: OrbitAskVisualDocument) {
        self.page = nil
        isLive = false
        OrbitAskVisualPool.shared.take(page, from: self)
    }

    private func showPicture() {
        guard !isLive else { return }
        picture = nil
        guard isNear, let record, let data = record.picture, record.pictureScheme == drawing?.theme.scheme else {
            return
        }
        Task { [weak self] in
            let decoded = await Self.decoded(data)
            guard let self, self.record === record, !self.isLive, self.isNear else { return }
            self.picture = decoded
        }
    }

    @concurrent
    private static func encoded(_ picture: CGImage) async -> Data? { picture.ohmPNG }

    @concurrent
    private static func decoded(_ data: Data) async -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    // MARK: - Actions - Exporting

    func currentPicture() async -> CGImage? {
        if let page, isLive { return await page.picture() }
        return picture
    }

    func currentState() async -> OrbitAskVisualState? { await page?.state() ?? record?.state }

    /// A sheet has its own viewport but edits the same visual.
    func restore(_ state: OrbitAskVisualState) {
        guard record?.state != state, let drawing else { return }
        record?.state = state
        onState?(drawing.block.key, state)
        if let page { draw(in: page) }
    }

    func svg() async -> Data? {
        wake()
        await work?.value
        return await page?.svg()
    }
}

extension CGImage {
    var ohmPNG: Data? {
        let data = NSMutableData()
        guard let file = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(file, self, nil)
        return CGImageDestinationFinalize(file) ? data as Data : nil
    }
}
