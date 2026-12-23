import Observation
import UIKit
import WebKit

/// Small pictures of pages for the tab overview, kept in memory only and
/// dropped with the Space they came from.
@Observable
@MainActor
final class MobileTabPictures {
    // MARK: - Types

    private struct Picture {
        let image: UIImage
        let spaceID: UUID
    }

    // MARK: - Static Variables

    /// Wide enough to stand in for a page while WebKit draws it again.
    private static let width: CGFloat = 360
    /// The width of a card, which is all an older picture has to fill.
    private static let cardWidth: CGFloat = 180
    private static let capacity = 40
    /// How many of the latest pictures keep their full width.
    private static let fullCapacity = 4

    // MARK: - Variables

    private var pictures: [UUID: Picture] = [:]
    /// The tab whose picture is being taken, which its old one can't stand in
    /// for yet.
    private(set) var pendingTabID: UUID?
    /// The tab on its way out of its card as its picture. Bringing its page in takes more than a frame, so that waits
    /// until it is there.
    var landingTabID: UUID?
    /// Counts the times pictures were dropped, so one still being taken then
    /// is dropped too.
    @ObservationIgnored private var generation = 0
    /// The tabs pictured, oldest first.
    @ObservationIgnored private var order: [UUID] = []

    // MARK: - Actions

    subscript(tabID: UUID) -> UIImage? { pictures[tabID]?.image }

    /// Pictures what `page` shows now, unless it is off screen or has shown
    /// nothing yet, which would replace a good picture with a blank one.
    func capture(_ page: MobileBrowserPage) {
        guard canPicture(page) else { return }
        let webView = page.webView
        let configuration = WKSnapshotConfiguration()
        configuration.snapshotWidth = NSNumber(value: Self.width)
        configuration.afterScreenUpdates = false
        let tabID = page.tabID
        let spaceID = page.spaceID
        let generation = generation
        pendingTabID = tabID
        Task {
            let taken = try? await webView.takeSnapshot(configuration: configuration)
            // Made ready off the main thread, which would otherwise copy it as it first draws.
            let image = await taken?.byPreparingForDisplay()
            if let image, generation == self.generation {
                keep(Picture(image: image, spaceID: spaceID), for: tabID)
            }
            if pendingTabID == tabID { pendingTabID = nil }
        }
    }

    /// Has `page` stand in its card itself until it is pictured, since its last picture may be old.
    func expect(_ page: MobileBrowserPage?) {
        pendingTabID = page.flatMap { canPicture($0) ? $0.tabID : nil }
    }

    private func canPicture(_ page: MobileBrowserPage) -> Bool {
        page.committedNavigationCount > 0 && page.webView.window != nil && page.webView.bounds.width > 0
            && page.webView.url != nil
    }

    /// Drops every picture of a Space in `spaceIDs`.
    func forget(spaces spaceIDs: Set<UUID>) {
        generation += 1
        pictures = pictures.filter { !spaceIDs.contains($0.value.spaceID) }
        order.removeAll { pictures[$0] == nil }
    }

    /// Drops every picture, when the system runs short of memory.
    func forgetAll() {
        generation += 1
        pictures = [:]
        order = []
    }

    private func keep(_ picture: Picture, for tabID: UUID) {
        pictures[tabID] = picture
        order.removeAll { $0 == tabID }
        order.append(tabID)
        while order.count > Self.capacity { pictures[order.removeFirst()] = nil }
        if order.count > Self.fullCapacity { shrinkPicture(of: order[order.count - Self.fullCapacity - 1]) }
    }

    /// Makes an older picture small. A page's picture takes some 10 MB at its
    /// full width, and a quarter of that as a card.
    private func shrinkPicture(of tabID: UUID) {
        guard let picture = pictures[tabID], picture.image.size.width > Self.cardWidth else { return }
        let size = CGSize(
            width: Self.cardWidth, height: picture.image.size.height * Self.cardWidth / picture.image.size.width)
        picture.image.prepareThumbnail(of: size) { [weak self] small in
            Task { @MainActor in
                guard let self, let small, self.pictures[tabID]?.image === picture.image else { return }
                self.pictures[tabID] = Picture(image: small, spaceID: picture.spaceID)
            }
        }
    }
}
