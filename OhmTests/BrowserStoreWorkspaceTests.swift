import Foundation
import XCTest

@testable import Ohm

@MainActor
final class BrowserStoreWorkspaceTests: XCTestCase {
    func testTemporaryWorkspaceCannotDeleteItsBorrowedProfile() async throws {
        let source = BrowserStore(seed: .preview)
        let assignment = BrowserSpaceRuntimeAssignment(space: try XCTUnwrap(source.shownSpace))
        let temporary = try XCTUnwrap(source.makeTemporaryWindowStore(in: assignment))
        let deleter = WorkspaceDataDeleter()
        let before = source.sessionSeed

        do {
            try await temporary.deleteSpace(assignment.spaceID, dataDeleter: deleter)
            XCTFail("The workspace must not delete its borrowed profile")
        } catch {
            XCTAssertEqual(
                error as? Rejection,
                .borrowedProfileRequiresOwner(BorrowedProfileRequiresOwner(workspaceID: temporary.family.workspaceID)))
        }
        XCTAssertFalse(deleter.wasCalled)
        XCTAssertEqual(source.sessionSeed, before)
    }

    /// The core lets a Space go only once its profile is erased, which a
    /// Sub-Space has too, so a Space made with a refused name needs both steps.
    func testASpaceMadeWithARefusedNameGoesWithoutADeletionLeftBehind() async throws {
        let store = BrowserStore(seed: .preview)
        let partner = try XCTUnwrap(store.shownSpace)
        let before = store.spaceModels.map(\.id)

        for partnerID in [nil, partner.id] {
            let id = UUID()
            try store.addSpace(id, sharingWith: partnerID, shows: false)
            let refusal = store.updateSpaceIdentity(
                id, name: String(repeating: "a", count: 201), symbol: "circle", accent: .indigo)
            XCTAssertNotNil(refusal)

            try await store.deleteSpace(id, dataDeleter: UnshownSpaceDataDeleter(browser: store))

            XCTAssertEqual(store.workspaceModel?.spaceDeletions, [])
            XCTAssertTrue(store.deletingSpaceIDs.isEmpty)
            XCTAssertEqual(store.spaceModels.map(\.id), before)
            XCTAssertEqual(store.shownSpace?.id, partner.id)
        }
    }
}

@MainActor
private final class WorkspaceDataDeleter: BrowserSpaceDataDeleting {
    var wasCalled = false

    func deleteData(for deletion: SpaceDeletionState) async throws {
        wasCalled = true
    }
}
