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

    @Test("LinkBrowserView never exposes tabs from Private Spaces")
    @MainActor
    func linkBrowserViewExcludesPrivateTabs() {
        let store = BrowserStore.sample()
        let regularSpaceID = store.activeSpaceID
        _ = store.openTab(url: URL(string: "https://github.com/ohm")!, title: "Ohm Repo", space: regularSpaceID)
        let privateSpace = store.ensurePrivateSpace()
        _ = store.openTab(url: URL(string: "https://private.example.com/vault")!, title: "Private Vault", space: privateSpace.id)

        let view = LinkBrowserView(store: store)
        let exported = view.shareableTabs()
        #expect(exported.contains(where: { $0.urlString == "https://github.com/ohm" }))
        #expect(!exported.contains(where: { $0.urlString.contains("private.example.com") }))
    }

    @Test("Incoming remote tab never lands in a Private Space even when Private is active")
    @MainActor
    func incomingTabRedirectsOutOfPrivateSpace() {
        let store = BrowserStore.sample()
        let privateSpace = store.ensurePrivateSpace()
        store.selectSpace(privateSpace.id)
        #expect(store.activeSpace?.kind == .private)

        let opened = store.receiveSharedTab(
            urlString: "https://docs.swift.org",
            title: "Swift Docs",
            fromDeviceName: "Mac mini"
        )
        #expect(opened != nil)
        if let opened {
            let space = store.space(opened.spaceID)
            #expect(space?.kind != .private)
            #expect(opened.whyOpened == "From Mac mini")
        }

        // Non-http(s) URLs are rejected outright.
        let rejected = store.receiveSharedTab(
            urlString: "javascript:alert(1)",
            title: "Bad",
            fromDeviceName: "Mac mini"
        )
        #expect(rejected == nil)
    }

    @Test("LinkedDevice persists cleanly across SQLite snapshot round-trip without stale live state")
    @MainActor
    func linkedDeviceSnapshotRoundTrip() throws {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-devicelink-test-\(UUID().uuidString).sqlite").path
        defer {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: path + suffix)
            }
        }

        let writer = BrowserStore.sample(storage: try OhmStorage(path: path))
        let device = LinkedDevice(
            name: "Mac Studio",
            kind: .macDesktop,
            publicKeyFingerprint: "abc123fingerprint",
            grantedScope: .approve,
            routes: [LinkRoute(kind: .tailscaleHTTPS, endpoint: "https://mac-studio.tail.ts.net")]
        )
        writer.linkDevice(device)
        writer.allowRemoteHosting = true
        writer.applyDeviceLiveState(
            DeviceLiveState(
                reachability: .nearby,
                shareableTabs: [
                    ShareableTab(
                        spaceName: "Work",
                        title: "Ephemeral Tab",
                        urlString: "https://example.com/live",
                        isActive: true
                    )
                ]
            ),
            for: device.id
        )
        try writer.saveState()

        let restored = BrowserStore.sample(storage: try OhmStorage(path: path))
        #expect(try restored.loadState())
        #expect(restored.allowRemoteHosting == true)
        #expect(restored.linkedDevices.count == 1)
        #expect(restored.linkedDevices.first?.name == "Mac Studio")
        #expect(restored.linkedDevices.first?.grantedScope == .approve)
        // Ephemeral live tabs must NOT be persisted in snapshot.
        #expect(restored.deviceLiveStates.isEmpty)

        // Updating scope and revoking clears selectedAskDeviceID and live state.
        restored.selectedAskDeviceID = device.id
        restored.updateDeviceScope(deviceID: device.id, scope: .fullControl)
        #expect(restored.linkedDevices.first?.grantedScope == .fullControl)
        restored.revokeDevice(id: device.id)
        #expect(restored.linkedDevices.isEmpty)
        #expect(restored.selectedAskDeviceID == nil)
    }
}
