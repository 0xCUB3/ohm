import Foundation
import Observation

/// What the Ad Blocker stopped a page from loading since its document
/// arrived, by the site each request was for.
@Observable
@MainActor
final class BrowserBlockedRequests {
    // MARK: - Types

    struct Site: Identifiable, Equatable {
        let host: String
        let count: Int
        var id: String { host }
    }

    // MARK: - Variables

    private(set) var total = 0
    private var counts: [String: Int] = [:]

    /// The sites blocked most, first.
    var sites: [Site] {
        counts.map { Site(host: $0.key, count: $0.value) }
            .sorted { $0.count == $1.count ? $0.host < $1.host : $0.count > $1.count }
    }

    // MARK: - Actions - Counting

    /// Counts requests for `host`, in the 30-day total too unless the page is
    /// private.
    func record(_ host: String, count: Int = 1, isPrivate: Bool) {
        total += count
        counts[host, default: 0] += count
        if !isPrivate { BrowserBlockingHistory.shared.record(count) }
    }

    func reset() {
        guard total > 0 else { return }
        total = 0
        counts = [:]
    }
}

/// How many requests the Ad Blocker stopped on each of the last 30 days. It
/// keeps numbers only, never the sites.
@Observable
@MainActor
final class BrowserBlockingHistory {
    // MARK: - Static Variables

    static let shared = BrowserBlockingHistory()
    private static let key = "ohm.adBlocker.blockedByDay"
    private static let days = 30
    private static let secondsPerDay: TimeInterval = 86_400
    private static let savingDelay: Duration = .seconds(5)

    // MARK: - Variables

    private var counts: [Int: Int]
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var saving: Task<Void, Never>?

    private static var today: Int { Int(Date.now.timeIntervalSince1970 / secondsPerDay) }

    var total: Int {
        let first = Self.today - Self.days + 1
        return counts.reduce(0) { $1.key >= first ? $0 + $1.value : $0 }
    }

    // MARK: - Initializers

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.dictionary(forKey: Self.key) as? [String: Int] ?? [:]
        counts = Dictionary(uniqueKeysWithValues: stored.compactMap { day, count in Int(day).map { ($0, count) } })
    }

    // MARK: - Actions - Counting

    func record(_ count: Int) {
        counts[Self.today, default: 0] += count
        guard saving == nil else { return }
        saving = Task { [weak self] in
            try? await Task.sleep(for: Self.savingDelay)
            self?.save()
        }
    }

    private func save() {
        saving = nil
        let first = Self.today - Self.days + 1
        counts = counts.filter { $0.key >= first }
        defaults.set(
            Dictionary(uniqueKeysWithValues: counts.map { (String($0.key), $0.value) }), forKey: Self.key)
    }
}
