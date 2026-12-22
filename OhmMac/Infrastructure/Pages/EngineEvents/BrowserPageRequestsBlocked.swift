/// The Ad Blocker of an engine that counts for its pages stopped requests of
/// the document the page shows, or the page now shows a new document.
struct BrowserPageRequestsBlocked: BrowserPageEngineEvent {
    // MARK: - Variables

    let startsDocument: Bool
    let hosts: [BlockedHost]

    // MARK: - Actions - Page

    func apply(to page: BrowserPage) {
        if startsDocument { page.blockedRequests.reset() }
        for blocked in hosts {
            page.blockedRequests.record(blocked.host, count: Int(blocked.count), isPrivate: page.isPrivateBrowsing)
        }
    }
}
