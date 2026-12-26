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

    @MainActor
    func testAnAwaitedReadLeavesTheMainActorFreeAndCancellingItKeepsTheState() async throws {
        let archive = GatedTabStateArchive(makeArchive())
        let coordinator = BrowserTabStateCoordinator(archive: archive)
        let url = try XCTUnwrap(URL(string: "https://example.com/page"))
        let assignment = BrowserTabRuntimeAssignment(tabID: UUID(), spaceID: UUID(), profileID: UUID())
        let (state, history) = (Data("state".utf8), Data("history".utf8))
        archive.archive(
            interactionState: state, url: url, history: history, profileID: assignment.profileID,
            tabID: assignment.tabID)
        archive.close()

        let abandoned = try XCTUnwrap(coordinator.beginReading(for: assignment, expecting: url))
        let read = try XCTUnwrap(coordinator.beginReading(for: assignment, expecting: url))
        XCTAssertFalse(read.isImmediate)
        let isBlocked = await archive.waitForReads(2)
        XCTAssertTrue(isBlocked, "Both reads wait on the disk at once while the main actor goes on.")
        abandoned.cancel()
        archive.open()
        await abandoned.finished()
        await read.finished()

        XCTAssertFalse(archive.readOnMainThread)
        XCTAssertTrue(coordinator.isCurrent(read))
        XCTAssertEqual(read.restoration().envelope?.interactionState, state)
        XCTAssertEqual(read.restoration().envelope?.history, history)

        coordinator.removeState(profileID: assignment.profileID, tabID: assignment.tabID)
        XCTAssertFalse(coordinator.isCurrent(read), "State removed after a read began must not come back through it.")
    }

    @MainActor
    func testOnlyATabTheLastSweepDidNotKnowOpensWithoutARead() throws {
        let coordinator = BrowserTabStateCoordinator(archive: makeArchive())
        let profileID = UUID()
        let known = BrowserTabRuntimeAssignment(tabID: UUID(), spaceID: UUID(), profileID: profileID)
        let new = BrowserTabRuntimeAssignment(tabID: UUID(), spaceID: known.spaceID, profileID: profileID)
        let copy = BrowserTabRuntimeAssignment(tabID: UUID(), spaceID: known.spaceID, profileID: profileID)
        XCTAssertFalse(coordinator.hasNothingKept(for: new), "Before a sweep, any tab may have state from last time.")

        coordinator.prune(keeping: [profileID: [known.tabID]])
        coordinator.prepareCopy(
            Data("copied".utf8), url: try XCTUnwrap(URL(string: "https://example.com/")), history: nil, for: copy)

        XCTAssertTrue(coordinator.hasNothingKept(for: new))
        XCTAssertFalse(coordinator.hasNothingKept(for: known))
        XCTAssertFalse(coordinator.hasNothingKept(for: copy))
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

/// Holds every read at a gate, as a slow disk would, and records what was read.
final class GatedTabStateArchive: BrowserTabStateArchiving, @unchecked Sendable {
    // MARK: - Variables

    private let base: BrowserTabStateArchive
    private let condition = NSCondition()
    private var isOpen = true
    private var waiting = 0
    private var reads: [UUID] = []
    private var sawMainThread = false

    /// Every tab read since the last `close()`, in order.
    var readTabIDs: [UUID] { condition.withLock { reads } }
    var readOnMainThread: Bool { condition.withLock { sawMainThread } }

    // MARK: - Initializers

    init(_ base: BrowserTabStateArchive) { self.base = base }

    // MARK: - Actions - Gate

    func close() {
        condition.withLock {
            isOpen = false
            reads = []
        }
    }

    func open() {
        condition.withLock {
            isOpen = true
            condition.broadcast()
        }
    }

    /// Waits until `count` reads stand at the gate together.
    @MainActor
    func waitForReads(_ count: Int) async -> Bool {
        for _ in 0..<200 {
            if condition.withLock({ waiting }) >= count { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    // MARK: - Actions - Archive

    func archivedState(profileID: UUID, tabID: UUID) -> Data? {
        let isMainThread = Thread.isMainThread
        condition.withLock {
            reads.append(tabID)
            sawMainThread = sawMainThread || isMainThread
            waiting += 1
            // A read the main actor waits for would never see the gate open, so it gives up in the end.
            let deadline = Date(timeIntervalSinceNow: 10)
            while !isOpen, condition.wait(until: deadline) {}
            waiting -= 1
        }
        return base.archivedState(profileID: profileID, tabID: tabID)
    }

    func archive(interactionState: Data, url: URL?, history: Data?, profileID: UUID, tabID: UUID) {
        base.archive(interactionState: interactionState, url: url, history: history, profileID: profileID, tabID: tabID)
    }

    func removeState(profileID: UUID, tabID: UUID) { base.removeState(profileID: profileID, tabID: tabID) }
    func removeStates(profileID: UUID) { base.removeStates(profileID: profileID) }
    func pruneStates(keeping tabIDsByProfileID: [UUID: Set<UUID>]) { base.pruneStates(keeping: tabIDsByProfileID) }
    func flushPendingWrites() async { await base.flushPendingWrites() }
}
