import Foundation
import OhmCore
import OhmDeviceLink

/// A device that asks this Mac to link, as the person sees it.
public struct DeviceLinkRequest: Identifiable, Sendable, Equatable {
    public let id: UUID
    /// The name the device gave itself, fit to show. Nothing vouches for it.
    public let deviceName: String
    public let deviceKind: DeviceKind
    /// What it may do once linked.
    public let scope: DeviceLinkScope
    /// The number both screens show.
    public let number: String
    public let expiresAt: Date
}

/// Decides which devices may put a question on this Mac's screen, and when one
/// is linked: one question at a time, `limit` of them in `window`, none from a
/// device the person canceled within `cooldown`, and a link only once both
/// screens agreed before the question ran out. Devices that connect and never
/// reach the screen spend `tries`, not the questions a person answers.
struct LinkRequestDesk {
    // MARK: - Types

    enum Party { case person, device }

    private struct Question {
        let id: UUID
        let fingerprint: String
        let expiresAt: Date
        var agreed: Set<Party> = []
    }

    // MARK: - Static Variables

    static let lifetime: TimeInterval = 120
    static let cooldown: TimeInterval = 60
    static let window: TimeInterval = 600
    static let limit = 5
    static let tries = 20

    // MARK: - Variables

    private var question: Question?
    private var triedAt: [Date] = []
    private var askedAt: [Date] = []
    private var canceledAt: [String: Date] = [:]

    // MARK: - Actions

    /// Opens the question `id`, or says why it can't.
    mutating func open(_ id: UUID, for fingerprint: String, now: Date = Date()) -> LinkRefusal? {
        triedAt.removeAll { now.timeIntervalSince($0) >= Self.window }
        askedAt.removeAll { now.timeIntervalSince($0) >= Self.window }
        canceledAt = canceledAt.filter { now.timeIntervalSince($0.value) < Self.cooldown }
        guard question == nil else { return .busy }
        guard triedAt.count < Self.tries, askedAt.count < Self.limit, canceledAt[fingerprint] == nil else {
            return .tooOften
        }
        triedAt.append(now)
        question = Question(id: id, fingerprint: fingerprint, expiresAt: now.addingTimeInterval(Self.lifetime))
        return nil
    }

    /// Notes that the open question reaches the screen.
    mutating func ask(now: Date = Date()) {
        askedAt.append(now)
    }

    /// Notes that `party` confirmed the number, and answers whether that links
    /// the device, which it does once.
    mutating func agree(_ id: UUID, _ party: Party, now: Date = Date()) -> Bool {
        guard var asked = question, asked.id == id, now < asked.expiresAt, asked.agreed.count < 2 else { return false }
        asked.agreed.insert(party)
        question = asked
        guard asked.agreed.count == 2 else { return false }
        // Somebody is at both screens, so the next device starts from none.
        (triedAt, askedAt) = ([], [])
        return true
    }

    /// Closes the question `id`. A device the person canceled waits before it may ask again.
    mutating func close(_ id: UUID, canceled: Bool = false, now: Date = Date()) {
        guard let asked = question, asked.id == id else { return }
        if canceled { canceledAt[asked.fingerprint] = now }
        question = nil
    }
}
