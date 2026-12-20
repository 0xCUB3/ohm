import Foundation

/// Formal state machine governing peer-to-peer browser sync over Device Link
/// (Bonjour LAN and Tailscale TCP/HTTPS): explicit opt-in, per-device sync grant,
/// authenticated and key-pinned channels, sticky revocation, Private and protected
/// Space isolation (both claimed destination and existing local owner), nested
/// remote-apply echo suppression, and monotonically non-decreasing revocation epochs.
public struct PeerSyncGate: Sendable, Equatable, Codable {
    public var syncOptedIn: Bool = false
    public var peerSyncGranted: Bool = false
    public var peerLinked: Bool = false
    public var peerRevoked: Bool = false
    public var channelAuthenticated: Bool = false
    public var keyPinned: Bool = false
    public var targetIsPrivate: Bool = false
    public var targetIsProtected: Bool = false
    public var remoteApplyDepth: Int = 0
    public var syncEpoch: Int = 0
    public var previousSyncEpoch: Int = 0
    public var exchangeEpoch: Int = 0
    public var exportAllowed: Bool = false
    public var applyAllowed: Bool = false
    public var pushTriggered: Bool = false

    public init() {}

    // gdp: law Revoked peer is never simultaneously linked: peerRevoked implies !peerLinked
    // gdp: law Export requires opt-in, per-device grant, active peer, authenticated pinned channel, and current epoch: exportAllowed implies (syncOptedIn && peerSyncGranted && peerLinked && !peerRevoked && channelAuthenticated && keyPinned && exchangeEpoch == syncEpoch)
    // gdp: law Apply requires opt-in, per-device grant, active peer, authenticated pinned channel, and current epoch: applyAllowed implies (syncOptedIn && peerSyncGranted && peerLinked && !peerRevoked && channelAuthenticated && keyPinned && exchangeEpoch == syncEpoch)
    // gdp: law Private and protected spaces are never exported over peer sync: (targetIsPrivate || targetIsProtected) implies !exportAllowed
    // gdp: law Private and protected spaces are never overwritten by peer sync: (targetIsPrivate || targetIsProtected) implies !applyAllowed
    // gdp: law Nested remote merges never echo back as an outbound push: (remoteApplyDepth > 0) implies !pushTriggered
    // gdp: law Outbound push requires opt-in, grant, and active linked peer: pushTriggered implies (syncOptedIn && peerSyncGranted && peerLinked && !peerRevoked)
    // gdp: law Remote apply depth is never negative: remoteApplyDepth >= 0
    // gdp: law Sync epoch never decreases: syncEpoch >= previousSyncEpoch

    public mutating func setSyncOptIn(enabled: Bool) {
        previousSyncEpoch = syncEpoch
        if syncOptedIn != enabled && !enabled {
            syncEpoch += 1
        }
        syncOptedIn = enabled
        exportAllowed = false
        applyAllowed = false
        pushTriggered = false
    }

    public mutating func setPeerSyncGrant(granted: Bool) {
        previousSyncEpoch = syncEpoch
        if peerSyncGranted != granted && !granted {
            syncEpoch += 1
        }
        peerSyncGranted = granted
        exportAllowed = false
        applyAllowed = false
        pushTriggered = false
    }

    /// Attaches a live transport channel for a peer. Never clears a prior revocation;
    /// a revoked peer must go through `reauthorizeAfterPairing()` first.
    public mutating func attachPeer(authenticated: Bool, pinned: Bool) {
        previousSyncEpoch = syncEpoch
        if !peerRevoked && authenticated && pinned {
            peerLinked = true
            channelAuthenticated = true
            keyPinned = true
            exchangeEpoch = syncEpoch
        } else {
            channelAuthenticated = false
            keyPinned = false
        }
        exportAllowed = false
        applyAllowed = false
        pushTriggered = false
    }

    /// Explicitly clears revocation when the user freshly re-pairs the device.
    public mutating func reauthorizeAfterPairing(syncGranted: Bool) {
        previousSyncEpoch = syncEpoch
        peerRevoked = false
        peerLinked = false
        peerSyncGranted = syncGranted
        channelAuthenticated = false
        keyPinned = false
        syncEpoch += 1
        exportAllowed = false
        applyAllowed = false
        pushTriggered = false
    }

    public mutating func detachChannel() {
        previousSyncEpoch = syncEpoch
        channelAuthenticated = false
        keyPinned = false
        exportAllowed = false
        applyAllowed = false
        pushTriggered = false
    }

    public mutating func revokePeer() {
        previousSyncEpoch = syncEpoch
        peerLinked = false
        peerRevoked = true
        peerSyncGranted = false
        channelAuthenticated = false
        keyPinned = false
        syncEpoch += 1
        exportAllowed = false
        applyAllowed = false
        pushTriggered = false
    }

    public mutating func beginExchange(epoch: Int) {
        previousSyncEpoch = syncEpoch
        exchangeEpoch = epoch
        exportAllowed = false
        applyAllowed = false
    }

    @discardableResult
    public mutating func authorizeExport(isPrivate: Bool, isProtected: Bool) -> Bool {
        targetIsPrivate = isPrivate
        targetIsProtected = isProtected
        applyAllowed = false
        if syncOptedIn && peerSyncGranted && peerLinked && !peerRevoked && channelAuthenticated && keyPinned
            && exchangeEpoch == syncEpoch && !isPrivate && !isProtected
        {
            exportAllowed = true
            return true
        }
        exportAllowed = false
        return false
    }

    @discardableResult
    public mutating func authorizeApply(isPrivate: Bool, isProtected: Bool) -> Bool {
        targetIsPrivate = isPrivate
        targetIsProtected = isProtected
        exportAllowed = false
        if syncOptedIn && peerSyncGranted && peerLinked && !peerRevoked && channelAuthenticated && keyPinned
            && exchangeEpoch == syncEpoch && !isPrivate && !isProtected
        {
            applyAllowed = true
            return true
        }
        applyAllowed = false
        return false
    }

    public mutating func beginRemoteApply() {
        remoteApplyDepth += 1
        exportAllowed = false
        applyAllowed = false
        pushTriggered = false
    }

    public mutating func endRemoteApply() {
        if remoteApplyDepth > 0 {
            remoteApplyDepth -= 1
        }
        exportAllowed = false
        applyAllowed = false
    }

    @discardableResult
    public mutating func notifyLocalJournalChange() -> Bool {
        exportAllowed = false
        applyAllowed = false
        if syncOptedIn && peerSyncGranted && peerLinked && !peerRevoked && remoteApplyDepth == 0 {
            pushTriggered = true
            return true
        }
        pushTriggered = false
        return false
    }
}
