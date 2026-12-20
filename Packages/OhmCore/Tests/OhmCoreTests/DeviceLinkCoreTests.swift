import Foundation
import Testing

@testable import OhmCore

@Suite("Device Link Core")
struct DeviceLinkCoreTests {
    @Test("ShareableTab structurally blocks Private Spaces and non-web schemes")
    func shareableTabBlocksPrivateAndNonHTTP() {
        let profileID = UUID()
        let regularSpace = BrowserSpace(profileID: profileID, name: "Work", kind: .everyday)
        let privateSpace = BrowserSpace(profileID: profileID, name: "Private", kind: .private)
        let webTab = BrowserTab(spaceID: regularSpace.id, title: "Stripe", urlString: "https://stripe.com/docs")
        let privateTab = BrowserTab(spaceID: privateSpace.id, title: "Secret", urlString: "https://example.com/secret")
        let fileTab = BrowserTab(spaceID: regularSpace.id, title: "Local", urlString: "file:///etc/hosts")
        let blankTab = BrowserTab(spaceID: regularSpace.id, title: "New Tab", urlString: "about:blank")

        #expect(ShareableTab(tab: webTab, space: regularSpace) != nil)
        #expect(ShareableTab(tab: privateTab, space: privateSpace) == nil)
        #expect(ShareableTab(tab: fileTab, space: regularSpace) == nil)
        #expect(ShareableTab(tab: blankTab, space: regularSpace) == nil)
    }

    @Test("LinkedDevice JSON persistence round-trips identity, routes, granted scope, and ISO 8601 dates")
    func linkedDeviceJSONPersistenceRoundTrip() throws {
        let pairedAt = Date(timeIntervalSince1970: 1_760_000_000)
        let lastSeenAt = Date(timeIntervalSince1970: 1_760_003_600)
        let original = LinkedDevice(
            id: UUID(uuidString: "A1B2C3D4-E5F6-4789-ABCD-0123456789AB")!,
            name: "Mac Studio",
            kind: .macDesktop,
            publicKeyFingerprint: "fp-mac-studio-123",
            publicKeyData: Data([0x04, 0x01, 0x02, 0x03]),
            grantedScope: .approve,
            routes: [
                LinkRoute(kind: .bonjourLAN, endpoint: "mac-studio.local", port: 8443, serviceName: "ohm-mac"),
                LinkRoute(kind: .tailscaleHTTPS, endpoint: "mac-studio.tailnet.ts.net", port: 443),
            ],
            pairedAt: pairedAt,
            lastSeenAt: lastSeenAt
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode([original])

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode([LinkedDevice].self, from: data)

        #expect(decoded == [original])
        #expect(decoded.first?.grantedScope == .approve)
        #expect(decoded.first?.pairedAt == pairedAt)
        #expect(decoded.first?.lastSeenAt == lastSeenAt)
    }
}
