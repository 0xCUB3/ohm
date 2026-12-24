import CoreGraphics
import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers

/// One visual in one chat: live while it is near the screen, a picture while it isn't.
@MainActor
@Observable
final class OrbitAskVisualModel {
    // MARK: - Types

    enum Phase: Equatable {
        case waiting
        case ready
        case failed(OrbitAskVisualFailure)
    }

    /// What a visual leaves behind, for the next time any chat shows it.
    private final class Record {
        /// Its height at each width it had, in whole points, since the side and a tab differ.
        var heights: [Int: CGFloat] = [:]
        var isDrawing = false
        var state: OrbitAskVisualState?
        /// The visual as it looked, encoded, since a decoded picture is fifty times as large.
        var picture: Data?
        var pictureScheme = ""
    }

    // MARK: - Static Variables

    private static let records: NSCache<NSString, Record> = {
        let records = NSCache<NSString, Record>()
        records.countLimit = 200
        records.totalCostLimit = 24 << 20
        return records
    }()
    /// How long a visual stays live once it is off the screen, so scrolling back and forth costs nothing.
    private static let restTime = Duration.seconds(1)
    private static let glideTime = Duration.seconds(0.35)
    /// Nothing is drawn for a chat still sliding open.
    private static let narrowest: CGFloat = 160

    // MARK: - Variables

    private(set) var phase = Phase.waiting
    private(set) var height: CGFloat?
    /// The live page, once it is wanted. It shows when `isLive`.
    private(set) var page: OrbitAskVisualDocument?
    private(set) var isLive = false
    /// The visual as it looked last, shown until the page is live.
    private(set) var picture: CGImage?
    /// Whether one SVG is all it holds, which can be saved as one.
    private(set) var isDrawing = false

    /// Whether a visual that lands taller or shorter than its placeholder grows into place.
    @ObservationIgnored var glides = true
    /// It takes its first height while its top is above the window, so what is below should stay.
    @ObservationIgnored var onGrowAbove: () -> Void = {}
    @ObservationIgnored var onState: ((String, OrbitAskVisualState) -> Void)?
    @ObservationIgnored var onRequest: (@MainActor (OrbitAskVisualRequest) -> Void)?
    @ObservationIgnored private var drawing: OrbitAskVisualDrawing?
    @ObservationIgnored private var record: Record?
    @ObservationIgnored private var width: CGFloat = 0
    @ObservationIgnored private var isNear = false
    @ObservationIgnored private var isCut = false
    /// Whether the page is drawing, whose size counts once it is done.
    @ObservationIgnored private var isRendering = false
    @ObservationIgnored private var restarts = 0
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var rest: Task<Void, Never>?
    @ObservationIgnored private var glide: Task<Void, Never>?

    // MARK: - Actions - Showing

    /// Drops cached visual snapshots and measurements under critical memory pressure.
    static func relieveMemoryPressure() {
        records.removeAllObjects()
    }

    /// Sets what to draw. A visual already drawn keeps its page and only takes the new look.
    func set(_ next: OrbitAskVisualDrawing) {
        let isSame =
            drawing?.turnID == next.turnID && drawing?.block == next.block && drawing?.hasMoments == next.hasMoments
        let isRestyled = drawing?.theme != next.theme
        // More of a visual still being written is drawn over what shows of it, which stays until then.
        let continues = isLive && isNear && next.block.isComplete && drawing?.turnID == next.turnID
        drawing = next
        if !isSame {
            work?.cancel()
            glide?.cancel()
            if let page, !continues {
                // Returning a preview to the pool and immediately reclaiming it
                // detaches WebKit without changing the SwiftUI view identity.
                if isNear && next.block.isComplete {
                    page.clear(detaching: false)
                    isLive = false
                } else {
                    release(page)
                }
            }
            let key = next.key as NSString
            record = Self.records.object(forKey: key)
            if record == nil {
                let made = Record()
                made.state = next.state
                Self.records.setObject(made, forKey: key)
                record = made
            }
            isDrawing = record?.isDrawing ?? false
            if !continues {
                height = knownHeight
                phase = height == nil ? .waiting : .ready
                showPicture()
            }
            drawIfNear(replacing: true)
        } else if isRestyled {
            if isLive { page?.apply(next.theme) } else { showPicture() }
        }
    }

    /// Follows whether the visual is on the screen or about to be, `width` wide, and whether it starts above it.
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

    /// The person reached for the visual, so it must be live.
    func wake() {
        if page == nil { drawIfNear() } else { OrbitAskVisualPool.shared.touch(self) }
    }

    func retry() {
        restarts = 0
        phase = .waiting
        drawIfNear()
    }

    private func drawIfNear(replacing: Bool = false) {
        guard isNear, width >= Self.narrowest, replacing || page == nil, let drawing, drawing.block.isComplete,
            phase.allowsDrawing
        else { return }
        let page = page ?? OrbitAskVisualPool.shared.page(for: self)
        self.page = page
        page.onSize = { [weak self] size in
            // Until the visual shows, its placeholder keeps the room it has.
            if self?.isLive == true, self?.isRendering == false { self?.measured(size) }
        }
        page.onState = { [weak self, weak page] state in
            guard let self, self.page === page, self.record?.state != state else { return }
            self.record?.state = state
            self.onState?(drawing.block.key, state)
        }
        page.onRequest = { [weak self] in self?.onRequest?($0) }
        page.onStop = { [weak self] in self?.stopped() }
        // One in the chat already is as large as its place there.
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
            } catch let failure as OrbitAskVisualFailure where failure != .stopped {
                if !Task.isCancelled { self?.fail(failure, in: page) }
            } catch {
                if !Task.isCancelled { self?.fail(.stopped, in: page) }
            }
        }
    }

    /// Takes the visual's size, unless the chat has another width by now, as
    /// while its side slides open. The page then reports again.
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

    /// Grows from the placeholder's height in steps the chat lays out one by
    /// one. A SwiftUI animation would tell the scroll view the final height at
    /// once, and a chat kept at its end would jump there.
    private func glide(from start: CGFloat, to end: CGFloat) {
        height = start
        let clock = ContinuousClock()
        let began = clock.now
        glide = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(8))
                guard let self, !Task.isCancelled else { return }
                let share = min(1, (clock.now - began) / Self.glideTime)
                self.settle(at: share == 1 ? end : (start + (end - start) * (1 - pow(1 - share, 3))).rounded())
                if share == 1 { return }
            }
        }
    }

    private func settle(at next: CGFloat) {
        guard next != height else { return }
        if isCut { onGrowAbove() }
        height = next
    }

    /// The height it had at this width, or else at the closest one.
    private var knownHeight: CGFloat? {
        record?.heights.min { abs(CGFloat($0.key) - width) < abs(CGFloat($1.key) - width) }?.value
    }

    private func fail(_ failure: OrbitAskVisualFailure, in page: OrbitAskVisualDocument) {
        guard self.page === page else { return }
        phase = .failed(failure)
        release(page)
    }

    /// Draws once more after the page's process went, then says so.
    private func stopped() {
        guard let page else { return }
        isLive = false
        restarts += 1
        if restarts > 1 { fail(.stopped, in: page) } else { draw(in: page) }
    }

    // MARK: - Actions - Resting

    /// Keeps the visual's look and the state of its controls, and gives its page up.
    func putAway() async {
        guard let page, let record, let drawing else { return }
        guard isLive, !isRendering else {
            work?.cancel()
            return release(page)
        }
        async let state = page.state()
        let look = await page.picture()
        let saved = await state
        guard self.page === page, self.record === record else { return }
        if let saved, saved != record.state {
            record.state = saved
            onState?(drawing.block.key, saved)
        }
        if let look {
            let encoded = await Self.encoded(look)
            record.picture = encoded
            record.pictureScheme = drawing.theme.scheme
            Self.records.setObject(record, forKey: drawing.key as NSString, cost: encoded?.count ?? 0)
        }
        guard self.page === page, self.record === record else { return }
        if isNear { picture = look }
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
    private static func encoded(_ picture: CGImage) async -> Data? {
        picture.ohmPNG
    }

    @concurrent
    private static func decoded(_ data: Data) async -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    // MARK: - Actions - Exporting

    /// The visual as it looks now, woken first when it is only a picture.
    func currentPicture() async -> CGImage? {
        if let page, isLive { return await page.picture() }
        return picture
    }

    func currentState() async -> OrbitAskVisualState? {
        await page?.state() ?? record?.state
    }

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

extension OrbitAskVisualModel.Phase {
    fileprivate var allowsDrawing: Bool {
        if case .failed = self { return false }
        return true
    }
}

extension CGImage {
    /// The picture as a PNG file.
    var ohmPNG: Data? {
        let data = NSMutableData()
        guard let file = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(file, self, nil)
        return CGImageDestinationFinalize(file) ? data as Data : nil
    }
}
