import AppKit
import Observation
import OhmMemory
import SwiftUI
import XCTest

@testable import Ohm

@MainActor
final class BrowserSpaceAccessTests: XCTestCase {

    /// The stores the tests' controllers unlock Spaces of, which the
    /// controllers do not keep.
    private var stores: [BrowserStore] = []

    /// A store whose first Space asks for authentication, and a controller
    /// for its core that answers with `authenticator`.
    private func guardedStore(authenticator: any BrowserDeviceAuthenticating) throws
        -> (store: BrowserStore, access: BrowserSpaceAccessController, space: SpaceModel)
    {
        var session = SessionState.Seed.preview
        session.spaces[0].settings.accessPolicy = .deviceOwnerAuthentication
        let store = BrowserStore(seed: session)
        stores.append(store)
        let access = BrowserSpaceAccessController(core: store.core, authenticator: authenticator)
        return (store, access, try XCTUnwrap(store.spaceModels.first))
    }

    func testDeniedAuthenticationNeverUnlocksAPrivateSpace() async throws {
        let (_, access, space) = try guardedStore(
            authenticator: BrowserDeviceAuthenticatorStub(results: [.success(false)]))

        let unlocked = await access.unlock(space)

        XCTAssertFalse(unlocked)
        XCTAssertTrue(access.isLocked(space))
        XCTAssertEqual(access.lock(of: space), .locked)
    }

    func testALockWhileTheSystemAsksKeepsTheSpaceLocked() async throws {
        let authenticator = BrowserDeviceAuthenticatorStub(results: [.success(true)])
        let (_, access, space) = try guardedStore(authenticator: authenticator)
        authenticator.meanwhile = {
            XCTAssertEqual(access.lock(of: space), .asking)
            XCTAssertTrue(access.isLocked(space))
            access.lock(space.id)
        }

        let unlocked = await access.unlock(space)

        XCTAssertFalse(unlocked)
        XCTAssertEqual(access.lock(of: space), .locked)
    }

    /// The switch in a Space's settings: on locks at once, and only the owner takes it off.
    func testTheLockTurnsOnAtOnceAndOffOnlyOnceUnlocked() async throws {
        let (store, access, space) = try guardedStore(
            authenticator: BrowserDeviceAuthenticatorStub(results: [.success(true), .success(true)]))
        XCTAssertNotNil(store.setSpaceLock(false, in: space.id))
        XCTAssertEqual(access.lock(of: space), .locked)

        await access.unlock(space)
        XCTAssertNil(store.setSpaceLock(false, in: space.id))
        XCTAssertEqual(access.lock(of: space), .open)

        XCTAssertNil(store.setSpaceLock(true, in: space.id))
        XCTAssertEqual(access.lock(of: space), .locked)
        let unlocked = await access.unlock(space)
        XCTAssertTrue(unlocked)
        XCTAssertEqual(access.lock(of: space), .unlocked)
    }

    func testLockedSpaceIDsTracksProtectedSpacesAcrossWorkspaces() async throws {
        let (firstStore, access, firstSpace) = try guardedStore(
            authenticator: BrowserDeviceAuthenticatorStub(results: [.success(true)]))
        let secondSpaceSeed = SpaceState.Seed(
            name: "Second Vault",
            symbol: "lock",
            accent: .teal,
            folders: [],
            tabs: [TabState.Seed(title: "Secret", url: URL(string: "https://example.com"), placement: .current)],
            accessPolicy: .deviceOwnerAuthentication
        )
        let secondStore = BrowserStore(
            seed: SessionState.Seed(spaces: [secondSpaceSeed]),
            core: firstStore.core
        )
        stores.append(secondStore)
        let secondSpace = try XCTUnwrap(secondStore.spaceModels.first)
        XCTAssertNotEqual(firstSpace.id, secondSpace.id)
        XCTAssertTrue(secondSpace.settings.requiresAuthentication)

        let unlockChanged = expectation(description: "lockedSpaceIDs changed after unlock")
        let initial = withObservationTracking {
            access.lockedSpaceIDs
        } onChange: {
            unlockChanged.fulfill()
        }
        XCTAssertEqual(initial, [firstSpace.id, secondSpace.id])

        let unlocked = await access.unlock(secondSpace)
        XCTAssertTrue(unlocked)
        await fulfillment(of: [unlockChanged], timeout: 1)
        XCTAssertEqual(access.lockedSpaceIDs, [firstSpace.id])

        let relockChanged = expectation(description: "lockedSpaceIDs changed after lock")
        let afterUnlock = withObservationTracking {
            access.lockedSpaceIDs
        } onChange: {
            relockChanged.fulfill()
        }
        XCTAssertEqual(afterUnlock, [firstSpace.id])

        access.lock(secondSpace.id)
        await fulfillment(of: [relockChanged], timeout: 1)
        XCTAssertEqual(access.lockedSpaceIDs, [firstSpace.id, secondSpace.id])
    }

    func testBridgeAllowsMemoryTracksSpaceLockState() throws {
        let application = try BrowserMacApplication()
        let bridge = OhmOhmBrowserBridge(application: application)
        let space = try XCTUnwrap(application.browser.shownSpace)
        let workspace = application.browser.family.workspaceID
        let core = application.browser.core
        let unlockedAccess = MemoryAccessContext(spaceID: space.id.memorySpaceID, isPrivateSpace: false)

        XCTAssertTrue(bridge.allowsMemory(unlockedAccess))
        XCTAssertTrue(bridge.allowsMemory(MemoryAccessContext(spaceID: nil, isPrivateSpace: true)))
        XCTAssertTrue(bridge.allowsMemory(MemoryAccessContext(spaceID: nil, isPrivateSpace: false)))
        XCTAssertFalse(bridge.allowsMemory(MemoryAccessContext(spaceID: "not-a-uuid", isPrivateSpace: false)))
        XCTAssertFalse(bridge.allowsMemory(MemoryAccessContext(spaceID: UUID().memorySpaceID, isPrivateSpace: false)))

        XCTAssertNil(application.browser.setSpaceLock(true, in: space.id))
        application.spaceAccess.lock(space.id)
        XCTAssertFalse(bridge.allowsMemory(unlockedAccess))

        let requestID = UUID()
        try core.send(BeginUnlockingSpace(workspaceID: workspace, spaceID: space.id, requestID: requestID))
        try core.send(FinishUnlockingSpace(spaceID: space.id, requestID: requestID, authenticated: true))
        XCTAssertTrue(bridge.allowsMemory(unlockedAccess))

        application.spaceAccess.lock(space.id)
        XCTAssertFalse(bridge.allowsMemory(unlockedAccess))
    }

}

@MainActor
private final class BrowserDeviceAuthenticatorStub: BrowserDeviceAuthenticating {
    private var results: [Result<Bool, Error>]
    var meanwhile: @MainActor () -> Void = {}

    init(results: [Result<Bool, Error>]) {
        self.results = results
    }

    func authenticate(reason: String) async throws -> Bool {
        meanwhile()
        return try results.removeFirst().get()
    }
}
