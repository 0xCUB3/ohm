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
}
