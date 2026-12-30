import Foundation

extension CoreState {
    // MARK: - Actions - Content blocking

    /// How every page blocks ads and trackers: the device decides, the
    /// same in every Space. A Space's own policy no longer counts.
    var contentBlockingPolicy: ContentBlockingPolicy {
        filterLists.isOn ? .balanced : .off
    }

    /// Whether a page showing `origin`, or no site when nil, blocks ads and
    /// trackers: what the core answers `ContentBlockingApplies`, read from the
    /// state it published so every navigation can ask.
    func blocksContent(on origin: SiteOrigin?) -> Bool {
        contentBlockingPolicy.blocksContent && !blockingSites.contains { $0.origin == origin }
    }
}
