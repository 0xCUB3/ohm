import Foundation
import Testing

@testable import OhmCore

@Suite("PeerSyncGate Formal Invariants")
struct PeerSyncGateTests {
    @Test("Replays gdp-wired counterexample: authorizeApply then private authorizeExport clears applyAllowed")
    func crossAuthorizationDoesNotLeakApplyAllowedOnPrivateTarget() {
        var gate = PeerSyncGate()
        gate.setSyncOptIn(enabled: true)
        gate.setPeerSyncGrant(granted: true)
        gate.attachPeer(authenticated: true, pinned: true)

        let applied = gate.authorizeApply(isPrivate: false, isProtected: false)
        #expect(applied)
        #expect(gate.applyAllowed)

        // Previously left applyAllowed == true while targetIsPrivate == true.
        let exported = gate.authorizeExport(isPrivate: true, isProtected: false)
        #expect(!exported)
        #expect(!gate.exportAllowed)
        #expect(!gate.applyAllowed)
    }

    @Test("Replays gdp-wired buggy-variant counterexample: protected and private Spaces never export or apply")
    func protectedAndPrivateSpacesAlwaysDenied() {
        var gate = PeerSyncGate()
        gate.setSyncOptIn(enabled: true)
        gate.setPeerSyncGrant(granted: true)
        gate.attachPeer(authenticated: true, pinned: true)

        let exportProtected = gate.authorizeExport(isPrivate: false, isProtected: true)
        #expect(!exportProtected)
        #expect(!gate.exportAllowed)
        let applyProtected = gate.authorizeApply(isPrivate: false, isProtected: true)
        #expect(!applyProtected)
        #expect(!gate.applyAllowed)
        let exportPrivate = gate.authorizeExport(isPrivate: true, isProtected: false)
        #expect(!exportPrivate)
        let applyPrivate = gate.authorizeApply(isPrivate: true, isProtected: false)
        #expect(!applyPrivate)
    }

    @Test("Per-device sync grant is required even when global opt-in is enabled")
    func perDeviceGrantRequired() {
        var gate = PeerSyncGate()
        gate.setSyncOptIn(enabled: true)
        gate.attachPeer(authenticated: true, pinned: true)

        let deniedExport = gate.authorizeExport(isPrivate: false, isProtected: false)
        let deniedApply = gate.authorizeApply(isPrivate: false, isProtected: false)
        #expect(!deniedExport)
        #expect(!deniedApply)

        gate.setPeerSyncGrant(granted: true)
        let allowedExport = gate.authorizeExport(isPrivate: false, isProtected: false)
        #expect(allowedExport)
    }

    @Test("Sticky revocation blocks attachPeer until explicit reauthorizeAfterPairing and never decreases syncEpoch")
    func stickyRevocationAndMonotonicEpoch() {
        var gate = PeerSyncGate()
        gate.setSyncOptIn(enabled: true)
        gate.setPeerSyncGrant(granted: true)
        gate.attachPeer(authenticated: true, pinned: true)
        let initialEpoch = gate.syncEpoch
        let allowedBeforeRevoke = gate.authorizeExport(isPrivate: false, isProtected: false)
        #expect(allowedBeforeRevoke)

        gate.revokePeer()
        #expect(gate.peerRevoked)
        #expect(!gate.peerLinked)
        #expect(gate.syncEpoch > initialEpoch)

        // Calling attachPeer must NOT clear revocation.
        gate.attachPeer(authenticated: true, pinned: true)
        #expect(gate.peerRevoked)
        #expect(!gate.peerLinked)
        let blockedAfterAttach = gate.authorizeExport(isPrivate: false, isProtected: false)
        #expect(!blockedAfterAttach)

        let revokedEpoch = gate.syncEpoch
        gate.reauthorizeAfterPairing(syncGranted: true)
        #expect(!gate.peerRevoked)
        #expect(gate.syncEpoch >= revokedEpoch)
        gate.attachPeer(authenticated: true, pinned: true)

        // Stale exchange epoch is rejected.
        gate.beginExchange(epoch: initialEpoch)
        let staleExport = gate.authorizeExport(isPrivate: false, isProtected: false)
        #expect(!staleExport)

        gate.beginExchange(epoch: gate.syncEpoch)
        let freshExport = gate.authorizeExport(isPrivate: false, isProtected: false)
        #expect(freshExport)
    }

    @Test("Nested remote merges suppress outbound echo pushes until all active applies end")
    func nestedEchoSuppressionDuringRemoteApply() {
        var gate = PeerSyncGate()
        gate.setSyncOptIn(enabled: true)
        gate.setPeerSyncGrant(granted: true)
        gate.attachPeer(authenticated: true, pinned: true)

        gate.beginRemoteApply()
        gate.beginRemoteApply()
        #expect(gate.remoteApplyDepth == 2)
        let nestedEcho1 = gate.notifyLocalJournalChange()
        #expect(!nestedEcho1)

        gate.endRemoteApply()
        #expect(gate.remoteApplyDepth == 1)
        let nestedEcho2 = gate.notifyLocalJournalChange()
        #expect(!nestedEcho2)

        gate.endRemoteApply()
        #expect(gate.remoteApplyDepth == 0)
        let normalPush = gate.notifyLocalJournalChange()
        #expect(normalPush)
        #expect(gate.pushTriggered)
    }

    @Test("Unauthenticated or unpinned channels never authorize export or apply")
    func unauthenticatedOrUnpinnedChannelBlocked() {
        var gate = PeerSyncGate()
        gate.setSyncOptIn(enabled: true)
        gate.setPeerSyncGrant(granted: true)
        gate.attachPeer(authenticated: true, pinned: false)
        let unpinnedExport = gate.authorizeExport(isPrivate: false, isProtected: false)
        let unpinnedApply = gate.authorizeApply(isPrivate: false, isProtected: false)
        #expect(!unpinnedExport)
        #expect(!unpinnedApply)

        gate.attachPeer(authenticated: false, pinned: true)
        let unauthExport = gate.authorizeExport(isPrivate: false, isProtected: false)
        let unauthApply = gate.authorizeApply(isPrivate: false, isProtected: false)
        #expect(!unauthExport)
        #expect(!unauthApply)
    }
}
