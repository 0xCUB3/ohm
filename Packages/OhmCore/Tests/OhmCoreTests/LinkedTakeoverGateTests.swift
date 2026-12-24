import Foundation
import Testing

@testable import OhmCore

@Suite("Linked Takeover Gate")
struct LinkedTakeoverGateTests {
    @Test("Denies opening or streaming frames when unlinked, unpermitted, stale session, private, locked, or unowned")
    func deniesUnauthorizedOrHiddenTargets() {
        var gate = LinkedTakeoverGate()

        let unlinked = gate.open(
            linked: false, permitted: true, currentSession: true,
            isPrivate: false, isLocked: false, surfaceOwnedByThread: true)
        #expect(!unlinked && !gate.sendsFrame && !gate.active)

        let unpermitted = gate.open(
            linked: true, permitted: false, currentSession: true,
            isPrivate: false, isLocked: false, surfaceOwnedByThread: true)
        #expect(!unpermitted && !gate.sendsFrame && !gate.active)

        let staleSession = gate.open(
            linked: true, permitted: true, currentSession: false,
            isPrivate: false, isLocked: false, surfaceOwnedByThread: true)
        #expect(!staleSession && !gate.sendsFrame && !gate.active)

        let privateTarget = gate.open(
            linked: true, permitted: true, currentSession: true,
            isPrivate: true, isLocked: false, surfaceOwnedByThread: true)
        #expect(!privateTarget && !gate.sendsFrame && !gate.active)

        let lockedTarget = gate.open(
            linked: true, permitted: true, currentSession: true,
            isPrivate: false, isLocked: true, surfaceOwnedByThread: true)
        #expect(!lockedTarget && !gate.sendsFrame && !gate.active)

        let unownedSurface = gate.open(
            linked: true, permitted: true, currentSession: true,
            isPrivate: false, isLocked: false, surfaceOwnedByThread: false)
        #expect(!unownedSurface && !gate.sendsFrame && !gate.active)
    }

    @Test("Enforces mutual exclusion, stale geometry rejection, mid-stream Space lock, and safe disconnect/completion")
    func enforcesLifecycleInvariants() {
        var gate = LinkedTakeoverGate()
        let opened1 = gate.open(
            linked: true, permitted: true, currentSession: true,
            isPrivate: false, isLocked: false, surfaceOwnedByThread: true)
        #expect(opened1 && gate.sendsFrame && gate.humanControls && !gate.agentMayAct)

        // Stale geometry rejects input while matching geometry accepts.
        let staleInput = gate.authorizeInput(sameTarget: true, sameGeneration: false)
        #expect(!staleInput && !gate.acceptsInput)
        let freshInput = gate.authorizeInput(sameTarget: true, sameGeneration: true)
        #expect(freshInput && gate.acceptsInput && gate.humanControls && !gate.agentMayAct)

        // Mid-stream Space lock halts streaming and input immediately.
        let lockedFrame = gate.authorizeFrame(
            linked: true, permitted: true, currentSession: true,
            isPrivate: false, isLocked: true, surfaceOwnedByThread: true)
        #expect(!lockedFrame && !gate.sendsFrame && !gate.acceptsInput && !gate.active)

        // Disconnect never auto-resumes the waiting agent.
        let opened2 = gate.open(
            linked: true, permitted: true, currentSession: true,
            isPrivate: false, isLocked: false, surfaceOwnedByThread: true)
        #expect(opened2)
        gate.disconnect()
        #expect(gate.disconnected && !gate.resumesAgent && !gate.sendsFrame && !gate.acceptsInput)
        let afterDisconnect = gate.complete(personDone: true, sameTurn: true)
        #expect(!afterDisconnect && !gate.resumesAgent)

        // Completion resumes only when personDone && sameTurn on an active connected session.
        let opened3 = gate.open(
            linked: true, permitted: true, currentSession: true,
            isPrivate: false, isLocked: false, surfaceOwnedByThread: true)
        #expect(opened3)
        let wrongTurn = gate.complete(personDone: true, sameTurn: false)
        #expect(!wrongTurn && !gate.resumesAgent)

        let opened4 = gate.open(
            linked: true, permitted: true, currentSession: true,
            isPrivate: false, isLocked: false, surfaceOwnedByThread: true)
        #expect(opened4)
        let done = gate.complete(personDone: true, sameTurn: true)
        #expect(done && gate.resumesAgent && !gate.humanControls && gate.agentMayAct)
    }

    @Test("LinkedDevice.allowsRemoteTakeover defaults to false for new and legacy paired peers")
    func allowsRemoteTakeoverDefaultsFalse() throws {
        let fresh = LinkedDevice(
            name: "iPhone",
            kind: .iPhone,
            publicKeyFingerprint: "fp-iphone",
            grantedScope: .approve
        )
        #expect(!fresh.allowsRemoteTakeover)

        // Legacy paired.json without allowsRemoteTakeover never silently upgrades .approve peers.
        let legacyJSON = """
            {
              "id": "A1B2C3D4-E5F6-4789-ABCD-0123456789AB",
              "name": "iPad",
              "kind": "iPad",
              "publicKeyFingerprint": "fp-ipad",
              "publicKeyData": "",
              "grantedScope": "approve",
              "routes": [],
              "pairedAt": 0,
              "lastSeenAt": 0
            }
            """
        let decoded = try JSONDecoder().decode(LinkedDevice.self, from: Data(legacyJSON.utf8))
        #expect(decoded.grantedScope == .approve)
        #expect(!decoded.allowsRemoteTakeover)
    }
}
