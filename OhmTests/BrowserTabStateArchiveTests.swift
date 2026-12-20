import Foundation
import XCTest

@testable import Ohm

final class BrowserTabStateArchiveTests: XCTestCase {

    func testEngineStateKeepsChromiumAcrossVersionsButRejectsOtherEnginesAndWebKitBuilds() throws {
        let payload = Data("opaque engine history".utf8)
        let chromium = try XCTUnwrap(
            BrowserEngineInteractionState(
                engine: .chromium, version: "1", payload: payload
            ).encoded())
        let webkit = try XCTUnwrap(
            BrowserEngineInteractionState(
                engine: .webKit, version: "os-1", payload: payload
            ).encoded())

        XCTAssertEqual(BrowserEngineInteractionState.payload(chromium, engine: .chromium, version: "1"), payload)
        XCTAssertEqual(
            BrowserEngineInteractionState.payload(chromium, engine: .chromium, version: "2"), payload,
            "Chromium reads back history another version of it saved, so an engine update keeps it.")
        XCTAssertEqual(BrowserEngineInteractionState.payload(webkit, engine: .webKit, version: "os-1"), payload)
        XCTAssertNil(BrowserEngineInteractionState.payload(webkit, engine: .webKit, version: "os-2"))
        XCTAssertNil(BrowserEngineInteractionState.payload(chromium, engine: .webKit, version: "1"))
        XCTAssertNil(BrowserEngineInteractionState.payload(webkit, engine: .chromium, version: "os-1"))
        XCTAssertNil(BrowserEngineInteractionState.payload(chromium.dropLast(), engine: .chromium, version: "1"))
        XCTAssertNil(BrowserEngineInteractionState.payload(chromium.dropLast(), engine: .webKit, version: "1"))
        XCTAssertEqual(BrowserEngineInteractionState.payload(payload, engine: .webKit, version: "os-1"), payload)
        XCTAssertNil(BrowserEngineInteractionState.payload(payload, engine: .chromium, version: "1"))
        XCTAssertNil(BrowserEngineInteractionState(engine: .chromium, version: "1", payload: Data()).encoded())
    }

    func testTheCoresHistoryTravelsWithTheEngineStateAndEarlierFramesStillRestore() throws {
        let url = try XCTUnwrap(URL(string: "https://example.com/"))
        let state = Data("session".utf8)
        let history = Data("history".utf8)
        let current = try XCTUnwrap(
            BrowserTabStateEnvelope.decode(
                BrowserTabStateEnvelope(interactionState: state, url: url, history: history).encoded()))
        let earlier = try XCTUnwrap(
            BrowserTabStateEnvelope.decode(
                BrowserTabStateEnvelope(interactionState: state, url: url, history: history, formatVersion: 1)
                    .encoded()))

        XCTAssertEqual(current.history, history)
        XCTAssertEqual(current.interactionState, state)
        XCTAssertEqual(current.url, url)
        XCTAssertTrue(current.isRestorable)
        XCTAssertNil(earlier.history, "A version 1 frame, as earlier builds wrote it, carries no history.")
        XCTAssertEqual(earlier.interactionState, state)
        XCTAssertTrue(earlier.isRestorable)

        // A page with no engine state yet still keeps the core's history.
        let historyOnly = try XCTUnwrap(
            BrowserTabStateEnvelope.decode(
                BrowserTabStateEnvelope(interactionState: Data(), url: url, history: history).encoded()))
        XCTAssertEqual(historyOnly.history, history)
        XCTAssertTrue(historyOnly.isReadable)
        XCTAssertFalse(historyOnly.isRestorable, "An empty engine state is never handed to the engine.")
    }

    func testUnframedOrTruncatedDataDecodesToNothing() throws {
        let encoded = BrowserTabStateEnvelope(
            interactionState: Data("session".utf8),
            url: try XCTUnwrap(URL(string: "https://example.com/"))
        ).encoded()

        XCTAssertNil(BrowserTabStateEnvelope.decode(Data()))
        XCTAssertNil(BrowserTabStateEnvelope.decode(Data("not an envelope at all".utf8)))
        XCTAssertNil(
            BrowserTabStateEnvelope.decode(encoded.prefix(8)),
            "A file cut short must not decode into a partial session."
        )
        XCTAssertNil(
            BrowserTabStateEnvelope.decode(encoded.dropLast(encoded.count - 14)),
            "A header promising more bytes than the file holds must be refused."
        )
    }

    func testArchivedStateServesNewestPendingBytesAndClearsOnRemovalOrPrune() async throws {
        let archive = makeArchive()
        let profileID = UUID()
        let tabID = UUID()
        let keptTabID = UUID()
        let url = try XCTUnwrap(URL(string: "https://example.com/page"))
        let first = BrowserTabStateEnvelope(interactionState: Data("first".utf8), url: url)
        let second = BrowserTabStateEnvelope(interactionState: Data("second".utf8), url: url)

        archive.archive(
            interactionState: first.interactionState, url: url, history: nil, profileID: profileID, tabID: tabID)
        XCTAssertEqual(archive.archivedState(profileID: profileID, tabID: tabID), first.encoded())

        archive.archive(
            interactionState: second.interactionState, url: url, history: nil, profileID: profileID, tabID: tabID)
        XCTAssertEqual(archive.archivedState(profileID: profileID, tabID: tabID), second.encoded())

        archive.removeState(profileID: profileID, tabID: tabID)
        XCTAssertNil(archive.archivedState(profileID: profileID, tabID: tabID))

        archive.archive(
            interactionState: first.interactionState, url: url, history: nil, profileID: profileID, tabID: tabID)
        archive.archive(
            interactionState: second.interactionState, url: url, history: nil, profileID: profileID, tabID: keptTabID)
        archive.pruneStates(keeping: [profileID: [keptTabID]])
        XCTAssertNil(archive.archivedState(profileID: profileID, tabID: tabID))
        XCTAssertEqual(archive.archivedState(profileID: profileID, tabID: keptTabID), second.encoded())

        archive.removeStates(profileID: profileID)
        XCTAssertNil(archive.archivedState(profileID: profileID, tabID: keptTabID))
        await archive.flushPendingWrites()
        XCTAssertNil(archive.archivedState(profileID: profileID, tabID: keptTabID))
    }

    func testReArchivingIdenticalBytesPreservesInodeAndUpdatesModificationDate() async throws {
        let archive = makeArchive(maximumStatesPerProfile: 1)
        let profileID = UUID()
        let tabID = UUID()
        let otherTabID = UUID()
        let url = try XCTUnwrap(URL(string: "https://example.com/page"))
        let payload = Data("stable-state".utf8)
        let expected = BrowserTabStateEnvelope(interactionState: payload, url: url).encoded()
        let fileURL = archive.stateFileURL(profileID: profileID, tabID: tabID)

        archive.archive(interactionState: payload, url: url, history: nil, profileID: profileID, tabID: tabID)
        await archive.flushPendingWrites()

        let initialAttributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let initialInode = try XCTUnwrap(initialAttributes[.systemFileNumber] as? NSNumber)
        let backdated = Date(timeIntervalSinceNow: -60)
        try FileManager.default.setAttributes([.modificationDate: backdated], ofItemAtPath: fileURL.path)

        archive.archive(interactionState: payload, url: url, history: nil, profileID: profileID, tabID: tabID)
        await archive.flushPendingWrites()

        let updatedAttributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let updatedInode = try XCTUnwrap(updatedAttributes[.systemFileNumber] as? NSNumber)
        let updatedModifiedAt = try XCTUnwrap(updatedAttributes[.modificationDate] as? Date)
        XCTAssertEqual(updatedInode, initialInode, "Identical bytes should touch mtime without rewriting the file.")
        XCTAssertGreaterThan(updatedModifiedAt, backdated)

        // Evicting the tab via profile limit clears its digest, and even a
        // missing file falls back from setAttributes to an atomic rewrite.
        archive.archive(
            interactionState: Data("other".utf8), url: url, history: nil, profileID: profileID, tabID: otherTabID)
        await archive.flushPendingWrites()
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))

        archive.archive(interactionState: payload, url: url, history: nil, profileID: profileID, tabID: tabID)
        await archive.flushPendingWrites()
        let rewrittenAttributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let rewrittenInode = try XCTUnwrap(rewrittenAttributes[.systemFileNumber] as? NSNumber)
        XCTAssertNotEqual(rewrittenInode, initialInode, "Re-archiving after eviction should write a new file.")
        XCTAssertEqual(try Data(contentsOf: fileURL), expected)
    }

    @MainActor
    func testSeparateCoordinatorsSharingOneArchiveSeeLatestHistoryAndState() async throws {
        let archive = makeArchive()
        let firstCoordinator = BrowserTabStateCoordinator(archive: archive)
        let secondCoordinator = BrowserTabStateCoordinator(archive: archive)
        let url = try XCTUnwrap(URL(string: "https://example.com/page"))
        let assignment = BrowserTabRuntimeAssignment(tabID: UUID(), spaceID: UUID(), profileID: UUID())
        let firstState = Data("scene-one-state".utf8)
        let firstHistory = Data("scene-one-history".utf8)
        let secondState = Data("scene-two-state".utf8)
        let secondHistory = Data("scene-two-history".utf8)

        archive.archive(
            interactionState: firstState, url: url, history: firstHistory,
            profileID: assignment.profileID, tabID: assignment.tabID)
        XCTAssertEqual(firstCoordinator.history(for: assignment, expecting: url), firstHistory)

        // Another window archives newer state for the same tab before the first
        // window reads interactionState or retries opening it.
        archive.archive(
            interactionState: secondState, url: url, history: secondHistory,
            profileID: assignment.profileID, tabID: assignment.tabID)
        XCTAssertEqual(firstCoordinator.history(for: assignment, expecting: url), secondHistory)
        XCTAssertEqual(firstCoordinator.interactionState(for: assignment, expecting: url), secondState)
        XCTAssertEqual(secondCoordinator.history(for: assignment, expecting: url), secondHistory)

        // A removal through one coordinator is immediately visible to the other.
        secondCoordinator.removeState(profileID: assignment.profileID, tabID: assignment.tabID)
        XCTAssertNil(firstCoordinator.history(for: assignment, expecting: url))
        XCTAssertNil(firstCoordinator.interactionState(for: assignment, expecting: url))
        await archive.flushPendingWrites()
        XCTAssertNil(firstCoordinator.interactionState(for: assignment, expecting: url))
    }

    private func makeArchive(
        maximumStatesPerProfile: Int = BrowserTabStateArchive.defaultMaximumStatesPerProfile
    ) -> BrowserTabStateArchive {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("ohm-tab-state-archive-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
        }
        return BrowserTabStateArchive(rootDirectory: root, maximumStatesPerProfile: maximumStatesPerProfile)
    }
}
