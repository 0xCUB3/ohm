import Foundation
import XCTest

@testable import Ohm

/// The launch's side of the core's session file: the recovery screen restores
/// the checkpoint and launches again, a session from a newer release offers no
/// rollback, the cloud cursor restarts from a full pull, and an upgrade hands
/// the installed release's defaults to the core. The file-level contracts of
/// restore and adoption are the core's own tests.
@MainActor
final class BrowserCoreSessionRecoveryTests: XCTestCase {
    func testTheRecoveryScreenRestoresTheCheckpointAndThenLaunches() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        // Launch repair names a launch Space; this one already has it.
        var original = SessionState.Seed.preview
        original.defaultSpaceID = original.spaces[0].id
        // The journal of a device that staged the session.
        let staged = try await BrowserStoredSessionHarness.staged(seed: original)
        let journalData = try XCTUnwrap(try staged.storedPart("journal"))
        let journal = try StoredSyncJournal(journalData)
        try BrowserStoredSessionHarness.initialize(directory: directory, seed: original, journalData: journalData)
        do {
            _ = try OhmKernel(configuration: AppConfiguration(storageDirectory: directory.path))
        }
        try Data("unreadable original".utf8).write(to: directory.appendingPathComponent("session.sqlite"))
        var successfulLaunches = 0
        let launch = BrowserApplicationLaunch {
            do {
                let core = try OhmKernel(configuration: AppConfiguration(storageDirectory: directory.path))
                successfulLaunches += 1
                return core
            } catch { throw BrowserSessionStartupFailure(storageDirectory: directory, underlying: error) }
        }
        XCTAssertNil(launch.value)
        XCTAssertEqual(successfulLaunches, 0)
        XCTAssertNotNil(launch.failure?.checkpointDate)

        launch.restore()

        XCTAssertNil(launch.recoveryError)
        XCTAssertEqual(successfulLaunches, 1)
        let relaunched = try XCTUnwrap(launch.value)
        let restored = try BrowserCoreSessionAuthority.openStored(
            in: relaunched, favicons: InMemoryBrowserFaviconStore())
        let recovered = try BrowserStoredSessionHarness.storedJournal(in: directory)
        XCTAssertEqual(
            relaunched.state.workspaces[restored.workspaceID]?.sessionSeed, BrowserStore(seed: original).sessionSeed)
        XCTAssertNotEqual(recovered.deviceID, journal.deviceID)
        XCTAssertEqual(recovered.recordsJSON, journal.recordsJSON)
        // The core starts the cloud transport over from a full pull once it
        // opens the transport's state.
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: directory.appendingPathComponent("session.sqlite.cloud-recovery").path))
    }

    func testAnUnusableCheckpointReportsAnErrorAndANewerSessionOffersNoRollback() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("session.sqlite")
        let original = Data("original bytes".utf8)
        try original.write(to: file)
        try Data("invalid checkpoint".utf8).write(to: BrowserSessionRecovery.checkpointURL(in: directory))
        let launch = BrowserApplicationLaunch {
            do { return try OhmKernel(configuration: AppConfiguration(storageDirectory: directory.path)) } catch {
                throw BrowserSessionStartupFailure(storageDirectory: directory, underlying: error)
            }
        }
        launch.restore()
        XCTAssertNil(launch.value)
        XCTAssertNotNil(launch.recoveryError)
        XCTAssertEqual(try Data(contentsOf: file), original)

        let failure = BrowserSessionStartupFailure(
            storageDirectory: directory, underlying: Rejection.storageFromNewerApp(StorageFromNewerApp()))
        XCTAssertTrue(failure.requiresNewerApp)
        XCTAssertNil(failure.checkpointDate)
        XCTAssertThrowsError(try failure.restore())
    }
}
