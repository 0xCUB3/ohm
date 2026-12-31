import Foundation
import OhmDeviceLink

/// Control someone allowed just once, kept for the device that had it while its connection is briefly gone.
///
/// Allowing it once leaves at most one behind, and only if the share it was for was watched. It is good for one request
/// within a minute, and what comes of that leaves none.
struct OhmReconnectAllowance {
    // MARK: - Types

    /// How a share came by control it was allowed just once.
    enum Control {
        /// Someone at this Mac said so for this share.
        case consented
        /// The share before was allowed it, and dropped.
        case kept

        /// Whether it outlives its share's connection.
        func survives(hasStreamed: Bool) -> Bool { self == .consented && hasStreamed }
    }

    // MARK: - Static Variables

    private static let lifetime: Duration = .seconds(60)

    // MARK: - Variables

    private var kept: (peer: PeerContext, until: ContinuousClock.Instant)?

    // MARK: - Actions

    /// Takes note that `peer`'s share dropped while it had `control`, and whether anyone had watched it.
    mutating func shareDropped(
        with control: Control, hasStreamed: Bool, of peer: PeerContext, now: ContinuousClock.Instant = .now
    ) {
        kept = control.survives(hasStreamed: hasStreamed) ? (peer, now + Self.lifetime) : nil
    }

    mutating func covers(_ peer: PeerContext, now: ContinuousClock.Instant = .now) -> Bool {
        if let kept, now >= kept.until { self.kept = nil }
        return kept?.peer.isSameDevice(as: peer) == true
    }

    /// Uses up what is kept for `peer`, or answers nil when there is nothing.
    mutating func take(for peer: PeerContext, now: ContinuousClock.Instant = .now) -> Control? {
        guard covers(peer, now: now) else { return nil }
        kept = nil
        return .kept
    }

    /// Forgets it, or only what device `id` has when one is given.
    mutating func discard(for id: UUID? = nil) { if id == nil || kept?.peer.peerID == id { kept = nil } }
}
