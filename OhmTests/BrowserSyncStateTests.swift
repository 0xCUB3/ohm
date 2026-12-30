import XCTest

@testable import Ohm

/// The one Sync switch: what someone's older switches become, and which of
/// several ways to sync the status line speaks for.
@MainActor
final class BrowserSyncStateTests: XCTestCase {
    func testOlderSwitchesTurnNothingOnThatWasOff() {
        for (iCloud, direct, linked, choice) in [
            (false, false, false, BrowserSyncChoice.off),
            (false, false, true, .off),
            (false, true, true, .withoutICloud),
            (true, false, true, .withoutDevices),
            (true, false, false, .on),
            (true, true, true, .on),
        ] {
            let migrated = BrowserSyncChoice(iCloud: iCloud, direct: direct, hasLinkedDevices: linked)
            XCTAssertEqual(migrated, choice)
            XCTAssertEqual(migrated.usesICloud, iCloud)
            XCTAssertEqual(migrated.usesDevices && linked, direct && linked)
        }
    }

    func testOneWorkingPathIsEnoughAndOnlyWhatStopsSyncSpeaksOverIt() {
        func state(_ paths: BrowserSyncState..., choice: BrowserSyncChoice = .on) -> BrowserSyncState {
            .over(paths, choice: choice)
        }
        XCTAssertEqual(state(.upToDate, choice: .off), .off)
        XCTAssertEqual(state(), .needsYou(.linkDevice))
        // A Mac that is away or has sync off, or no iCloud account, says nothing while the other way works.
        for quiet: BrowserSyncState in [
            .waiting(.device("Mac")), .waiting(.syncOff(on: "Mac")), .needsYou(.signInToICloud), .needsYou(.linkDevice),
        ] {
            XCTAssertEqual(state(quiet, .upToDate), .upToDate)
            XCTAssertEqual(state(.upToDate, quiet), .upToDate)
        }
        XCTAssertEqual(state(.waiting(.syncOff(on: "Mac")), .needsYou(.signInToICloud)), .waiting(.syncOff(on: "Mac")))
        XCTAssertFalse(state(.waiting(.syncOff(on: "Mac"))).isStopped)
        XCTAssertEqual(state(.waiting(.iCloud(nil)), .upToDate), .waiting(.iCloud(nil)))
        XCTAssertEqual(state(.syncing, .needsYou(.chooseCopy), .upToDate), .needsYou(.chooseCopy))
    }

    /// Queued local edits waiting for CloudKit's background batching and initial
    /// launch checks report distinct non-spinning states instead of `.syncing`
    /// so the Start Page never shows a stuck spinning "Syncing…" pill while
    /// Settings still reflects accurate status.
    func testQueuedCloudUploadsAndInitialCheckDoNotReportSpinningSyncingState() {
        func status(_ phase: CloudSyncPhase) -> CloudSyncStatus {
            CloudSyncStatus(
                isEnabled: true, account: .available, phase: phase, problem: nil, failureMessage: nil,
                lastAttemptAt: nil, lastSuccessAt: nil, lastFetchedRecords: 0, lastUploadedRecords: 0,
                observedCloudRecords: nil, conflict: nil, skippedRecords: 0, requiresAppUpdate: false,
                cloudDataRemoved: false)
        }

        XCTAssertEqual(BrowserCloudSyncController.state(for: status(.checking)), .checking)
        XCTAssertEqual(BrowserCloudSyncController.state(for: status(.waitingToUpload)), .pendingUploads)
        XCTAssertEqual(BrowserCloudSyncController.state(for: status(.ready)), .upToDate)
        XCTAssertEqual(BrowserCloudSyncController.state(for: status(.syncing)), .syncing)
        XCTAssertEqual(BrowserCloudSyncController.state(for: status(.disabled)), .off)

        XCTAssertEqual(BrowserSyncState.over([.upToDate, .pendingUploads], choice: .on), .pendingUploads)
        XCTAssertEqual(BrowserSyncState.over([.upToDate, .checking], choice: .on), .upToDate)
        XCTAssertEqual(BrowserSyncState.over([.waiting(.device("Mac")), .checking], choice: .on), .checking)
    }
}
