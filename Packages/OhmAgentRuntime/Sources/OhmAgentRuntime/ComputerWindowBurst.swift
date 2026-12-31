import CoreGraphics
import Foundation

/// Notices when an action opens far more windows than anyone meant, such as Return on a selected inbox.
public struct ComputerWindowBurst: Sendable {
    // MARK: - Types

    private struct Key: Hashable {
        let chatID: UUID
        let pid: pid_t
    }

    // MARK: - Static Variables

    public static let limit = 5
    /// How long after an action new windows count as its doing.
    private static let memory: Duration = .seconds(10)

    // MARK: - Variables

    private var counts: [Key: (count: Int, at: ContinuousClock.Instant)] = [:]

    // MARK: - Initializers

    public init() {}

    // MARK: - Actions

    /// Notes that the app has `count` windows, and answers how many it opened since the last look when that is a burst.
    public mutating func look(
        chatID: UUID, pid: pid_t, count: Int, now: ContinuousClock.Instant = .now
    ) -> Int? {
        let last = counts.updateValue((count, now), forKey: Key(chatID: chatID, pid: pid))
        guard let last, now - last.at < Self.memory, count - last.count >= Self.limit else { return nil }
        return count - last.count
    }

    public mutating func removeResources(for pid: pid_t) { counts = counts.filter { $0.key.pid != pid } }

    public static func note(opened: Int) -> String {
        "The last action opened \(opened) windows at once. Look at the app before going on, and close what wasn't meant."
    }
}
