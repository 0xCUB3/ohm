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

    private static let width: CGFloat = 360
    private static let capacity = 40

    // MARK: - Variables

    private var pictures: [UUID: Picture] = [:]
    /// The tab whose picture is being taken, which its old one can't stand in
    /// for yet.
    private(set) var pendingTabID: UUID?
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
        let webView = page.webView
        guard page.committedNavigationCount > 0, webView.window != nil, webView.bounds.width > 0, webView.url != nil
        else { return }
        let configuration = WKSnapshotConfiguration()
        configuration.snapshotWidth = NSNumber(value: Self.width)
        configuration.afterScreenUpdates = false
        let tabID = page.tabID
        let spaceID = page.spaceID
        let generation = generation
        pendingTabID = tabID
        webView.takeSnapshot(with: configuration) { [weak self] image, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let image, generation == self.generation {
                    self.keep(Picture(image: image, spaceID: spaceID), for: tabID)
                }
                if self.pendingTabID == tabID { self.pendingTabID = nil }
            }
        }
    }

    /// Drops every picture of a Space in `spaceIDs`.
    func forget(spaces spaceIDs: Set<UUID>) {
        generation += 1
        pictures = pictures.filter { !spaceIDs.contains($0.value.spaceID) }
        order.removeAll { pictures[$0] == nil }
    }

    private func keep(_ picture: Picture, for tabID: UUID) {
        pictures[tabID] = picture
        order.removeAll { $0 == tabID }
        order.append(tabID)
        while order.count > Self.capacity { pictures[order.removeFirst()] = nil }
    }
}
