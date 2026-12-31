import Foundation
import OhmDeviceLink

/// Control someone allowed just once, kept for the device that had it while its connection is briefly gone.
///
/// Only a share that was being controlled leaves one behind. It is good for one request, and nothing makes one that ran
/// out good again.
struct OhmReconnectAllowance {
    // MARK: - Static Variables

    private static let lifetime: Duration = .seconds(60)

    // MARK: - Variables

    private var kept: (peer: PeerContext, until: ContinuousClock.Instant)?

    // MARK: - Actions

    /// Keeps control for `peer`, until `deadline` when it was kept before and nothing came of it.
    mutating func keep(
        for peer: PeerContext, until deadline: ContinuousClock.Instant? = nil, now: ContinuousClock.Instant = .now
    ) {
        kept = (peer, deadline ?? now + Self.lifetime)
    }

    mutating func covers(_ peer: PeerContext, now: ContinuousClock.Instant = .now) -> Bool {
        if let kept, now >= kept.until { self.kept = nil }
        return kept?.peer.isSameDevice(as: peer) == true
    }

    /// Uses it up, and answers how long it had, or nil when there is none for `peer`.
    mutating func take(for peer: PeerContext, now: ContinuousClock.Instant = .now) -> ContinuousClock.Instant? {
        guard covers(peer, now: now) else { return nil }
        defer { kept = nil }
        return kept?.until
    }

    /// Forgets it, or only what device `id` has when one is given.
    mutating func discard(for id: UUID? = nil) { if id == nil || kept?.peer.peerID == id { kept = nil } }
}
