import Foundation

extension CoreState {
    // MARK: - Actions - Content blocking

    /// How every page blocks ads and trackers: the device decides, the
    /// same in every Space. A Space's own policy no longer counts.
    var contentBlockingPolicy: ContentBlockingPolicy {
        filterLists.isOn ? .balanced : .off
    }
}
