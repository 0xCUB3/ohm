import Foundation

/// Hands the core the requests the Ad Blocker stopped on a page whose engine
/// reports each one as it happens, gathered for a moment, since a page that
/// loads has dozens stopped at once.
@MainActor
final class BrowserBlockedRequests {
    // MARK: - Static Variables

    private static let gathering: Duration = .milliseconds(250)

    // MARK: - Variables

    private let page: CorePage
    private var waiting: [String: Int] = [:]
    private var sending: Task<Void, Never>?

    // MARK: - Initializers

    init(page: CorePage) {
        self.page = page
    }

    // MARK: - Actions - Counting

    /// Counts one request for `host`.
    func record(_ host: String) {
        waiting[host, default: 0] += 1
        guard sending == nil else { return }
        sending = Task { [weak self] in
            try? await Task.sleep(for: Self.gathering)
            guard !Task.isCancelled else { return }
            self?.send()
        }
    }

    /// Hands over what waits, for the document that is about to go.
    func send() {
        sending?.cancel()
        sending = nil
        guard !waiting.isEmpty else { return }
        page.recordBlocked(
            waiting.map { BlockedHost(host: $0.key, count: $0.value) }, startsDocument: false)
        waiting = [:]
    }

    /// The page shows a new document, nothing of which was stopped yet.
    func startDocument() {
        send()
        page.recordBlocked([], startsDocument: true)
    }
}
