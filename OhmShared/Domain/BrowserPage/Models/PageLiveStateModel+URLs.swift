import Foundation

extension PageLiveStateModel {
    // MARK: - Static Variables

    /// What a page the core doesn't hold yet shows.
    static let blank = PageLiveStateModel(.blank)

    // MARK: - Variables

    /// The address of the document the page shows.
    var documentURL: URL? { url.flatMap(URL.init(address:)) }

    /// Where a navigation that has not committed is heading.
    var pendingNavigationURL: URL? { pendingURL.flatMap(URL.init(address:)) }

    /// The address the page shows the person, as the core resolved it.
    var displayURL: URL? { address.flatMap(URL.init(address:)) }
}
