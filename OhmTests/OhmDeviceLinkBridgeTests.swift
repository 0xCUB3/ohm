import Foundation
import OhmCore
import XCTest

@testable import Ohm

@MainActor
final class OhmDeviceLinkBridgeTests: XCTestCase {
    private struct WireInvite: Encodable {
        let version: Int
        let hostID: UUID
        let hostName: String
        let hostKind: DeviceKind
        let fingerprint: String
        let publicKeyBase64: String
        let code: String
        let secretHex: String
        let routes: [OhmCore.LinkRoute]
        let expiresAt: Date
    }

    func testInviteHostNameSanitizesControlsBidiQuotesWhitespaceAndLength() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let future = now.addingTimeInterval(120)

        let noisyURL = try makeInviteURL(
            hostName: "  \u{202E}Mac\n\t\u{0000}\u{0007}\u{200B}\u{2066}\"mini\"\u{2069}\u{201C}Pro\u{201D}  ",
            expiresAt: future
        )
        XCTAssertEqual(OhmDeviceLinkBridge.inviteHostName(from: noisyURL, now: now), "Mac mini Pro")

        let normalURL = try makeInviteURL(hostName: "Alex’s Mac mini", expiresAt: future)
        XCTAssertEqual(OhmDeviceLinkBridge.inviteHostName(from: normalURL, now: now), "Alex’s Mac mini")

        let longName = String(repeating: "a", count: 80)
        let longURL = try makeInviteURL(hostName: longName, expiresAt: future)
        let truncated = OhmDeviceLinkBridge.inviteHostName(from: longURL, now: now)
        XCTAssertEqual(truncated?.count, 64)
        XCTAssertEqual(truncated, String(repeating: "a", count: 64))

        let emptyAfterStripURL = try makeInviteURL(
            hostName: "\u{202E}\u{200B}\u{0007}\n\t\"“”",
            expiresAt: future
        )
        XCTAssertNil(OhmDeviceLinkBridge.inviteHostName(from: emptyAfterStripURL, now: now))

        let trailingSpaceBoundaryURL = try makeInviteURL(
            hostName: String(repeating: "x", count: 63) + " y",
            expiresAt: future
        )
        XCTAssertEqual(
            OhmDeviceLinkBridge.inviteHostName(from: trailingSpaceBoundaryURL, now: now),
            String(repeating: "x", count: 63)
        )
    }

    func testInviteHostNameRejectsExpiredInvite() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expiredURL = try makeInviteURL(hostName: "Mac mini", expiresAt: now)
        XCTAssertNil(OhmDeviceLinkBridge.inviteHostName(from: expiredURL, now: now))

        let pastURL = try makeInviteURL(hostName: "Mac mini", expiresAt: now.addingTimeInterval(-1))
        XCTAssertNil(OhmDeviceLinkBridge.inviteHostName(from: pastURL, now: now))
    }

    func testAnAnswerByICloudCountsOnlyAsItsLinkedDeviceSignedIt() async throws {
        let bridge = OhmDeviceLinkBridge()
        let identity = await bridge.identity()
        let device = { (scope: DeviceLinkScope) in
            LinkedDevice(
                id: identity.deviceID, name: "iPhone", kind: .iPhone, publicKeyFingerprint: identity.fingerprint,
                publicKeyData: identity.publicKeyData, grantedScope: scope)
        }
        let signed = await bridge.sign(UUID(), isAllowed: false)
        let answer = try XCTUnwrap(signed)
        XCTAssertFalse(bridge.hasSigned(answer), "A device that isn't linked")

        bridge.remember(device(.approve))
        XCTAssertTrue(bridge.hasSigned(answer))
        for (question, isAllowed) in [(answer.questionID, true), (UUID(), false)] {
            let forged = AgentAnswer(
                questionID: question, isAllowed: isAllowed, deviceID: answer.deviceID, signature: answer.signature)
            XCTAssertFalse(bridge.hasSigned(forged))
        }

        bridge.remember(device(.tabsOnly))
        XCTAssertFalse(bridge.hasSigned(answer), "A device that may not run Ask")
        _ = bridge.detach(identity.deviceID)
    }

    private func makeInviteURL(hostName: String, expiresAt: Date) throws -> URL {
        let payload = WireInvite(
            version: 1,
            hostID: UUID(),
            hostName: hostName,
            hostKind: .macDesktop,
            fingerprint: "test-fingerprint",
            publicKeyBase64: Data("key".utf8).base64EncodedString(),
            code: "123456",
            secretHex: "00112233445566778899aabbccddeeff",
            routes: [],
            expiresAt: expiresAt
        )
        let json = try JSONEncoder().encode(payload)
        let b64 = json.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        var components = URLComponents()
        components.scheme = "ohm"
        components.host = "pair"
        components.queryItems = [URLQueryItem(name: "d", value: b64)]
        return try XCTUnwrap(components.url)
    }
}
