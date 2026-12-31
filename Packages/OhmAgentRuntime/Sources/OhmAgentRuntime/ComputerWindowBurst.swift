import CoreGraphics
import Foundation

/// Notices when actions open far more windows than anyone meant, such as Return on a selected inbox, at once or in waves.
public struct ComputerWindowBurst: Sendable {
    // MARK: - Types

    private struct Key: Hashable {
        let chatID: UUID
        let pid: pid_t
    }

    private struct Look {
        let windows: Set<CGWindowID>
        let at: ContinuousClock.Instant
    }

    // MARK: - Static Variables

    public static let limit = 5
    /// How long new windows count together, and as the doing of the actions before them.
    private static let memory: Duration = .seconds(10)

    // MARK: - Variables

    /// The looks of the last while, oldest first. The first is what new windows are told by.
    private var looks: [Key: [Look]] = [:]

    // MARK: - Initializers

    public init() {}

    // MARK: - Actions

    /// Notes which windows the app has, and answers how many it opened within the last while when that is a burst. A
    /// burst is told once.
    public mutating func look(
        chatID: UUID, pid: pid_t, windows: Set<CGWindowID>, now: ContinuousClock.Instant = .now
    ) -> Int? {
        let key = Key(chatID: chatID, pid: pid)
        let look = Look(windows: windows, at: now)
        // After a pause, what opened meanwhile was the person's doing.
        guard var recent = looks[key], let last = recent.last, now - last.at < Self.memory else {
            looks[key] = [look]
            return nil
        }
        // The look before the while began still says what there was when it did.
        while recent.count > 1, now - recent[1].at >= Self.memory { recent.removeFirst() }
        let opened = windows.subtracting(recent[0].windows).count
        let isBurst = opened >= Self.limit
        looks[key] = isBurst ? [look] : recent + [look]
        return isBurst ? opened : nil
    }

    public mutating func removeResources(for pid: pid_t) { looks = looks.filter { $0.key.pid != pid } }

    public static func note(opened: Int) -> String {
        "The last actions opened \(opened) windows. Look at the app before going on, and close what wasn't meant."
    }
}
