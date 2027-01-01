import OhmCore
import OhmDeviceLink
import XCTest

@testable import OhmMobile

/// What a request says of its answer. Saying a Mac took one that it didn't would break without anyone noticing.
@MainActor
final class VersoRequestTests: XCTestCase {
    func testOnlyTheMacsReceiptConfirmsAnAnswerAndALockedSpaceTakesNone() async throws {
        let host = OhmIntelligenceHost { OhmIntelligence(local: { _, _ in nil }, hosting: { _, _ in nil }) }
        let made = host.activate()
        let (ask, bridge) = (made.ask, made.deviceLink.bridge)
        let mac = DeviceIdentity(name: "Mac", kind: .macDesktop)
        XCTAssertTrue(
            bridge.remember(
                LinkedDevice(
                    id: mac.deviceID, name: mac.name, kind: mac.kind, publicKeyFingerprint: mac.fingerprint,
                    publicKeyData: mac.publicKeyData, grantedScope: .approve)))
        ask.isSpaceLocked = { _ in false }
        let approval = BrowserAskApproval(
            id: UUID(), summary: "Push 2 commits", site: "", toolName: "shell", detail: "git push")
        let run = UUID()
        ask.threads = [
            BrowserAskThread(
                id: run, title: "", hostDeviceID: mac.deviceID, remoteSessionID: UUID(),
                turns: [.init(id: UUID(), prompt: "Push", reply: "", pendingApprovals: [approval], state: .running)],
                spaceID: UUID())
        ]
        func standing() -> VersoRequest.Standing? { VersoRequest(approval, of: run, in: ask)?.standing }
        let request = try XCTUnwrap(VersoRequest.waiting(in: ask).first)
        XCTAssertEqual(request.standing, .asking)

        ask.isSpaceLocked = { _ in true }
        request.answer(allowed: true, in: ask)
        XCTAssertTrue(ask.answerDeliveries.isEmpty, "Its Space locked after the button was drawn.")
        XCTAssertNil(standing())
        ask.isSpaceLocked = { _ in false }

        request.answer(allowed: true, in: ask)
        XCTAssertEqual(standing(), .sending)
        try await waitUntil("the Mac out of reach to be told of") { standing() != .sending }
        guard case .failed = standing() else { return XCTFail("It never reached a Mac.") }

        ask.threads[0].turns[0].actionReceipts = [.init(id: approval.id, outcome: .allowed, summary: "")]
        ask.threads[0].turns[0].pendingApprovals = []
        XCTAssertEqual(standing(), .confirmed(allowed: true))
        ask.threads[0].turns[0].actionReceipts = []
        XCTAssertNil(standing(), "Gone without a receipt, nobody knows how it was answered.")
        bridge.detach(mac.deviceID)
        await host.shutdown()
    }
}
