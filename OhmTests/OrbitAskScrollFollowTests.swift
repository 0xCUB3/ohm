import SwiftUI
import XCTest

@testable import Ohm

final class OrbitAskScrollFollowTests: XCTestCase {
    private func follows(
        _ follows: Bool, from old: (y: CGFloat, height: CGFloat), to new: (y: CGFloat, height: CGFloat),
        phase: ScrollPhase, scrolls: Bool = false
    ) -> Bool {
        OrbitAskScrollFollow.follows(
            follows, from: .init(contentOffsetY: old.y, contentHeight: old.height, viewportHeight: 400),
            to: .init(contentOffsetY: new.y, contentHeight: new.height, viewportHeight: 400), phase: phase,
            scrolls: scrolls)
    }

    func testOnlyThePersonStopsAChatFollowingItsEnd() {
        // The reply grew, or its layout moved the content up.
        XCTAssertTrue(follows(true, from: (600, 1000), to: (600, 1300), phase: .idle))
        XCTAssertTrue(follows(true, from: (600, 1000), to: (500, 1100), phase: .idle))
        // They scrolled up, with a trackpad and with a wheel.
        XCTAssertFalse(follows(true, from: (600, 1000), to: (590, 1000), phase: .interacting))
        XCTAssertFalse(follows(true, from: (600, 1000), to: (500, 1000), phase: .idle, scrolls: true))
        // A narrower chat puts its place right a moment after its size changed.
        XCTAssertTrue(follows(true, from: (600, 1000), to: (500, 1000), phase: .idle))
        // More text leaves them where they read, and coming back to the end follows again.
        XCTAssertFalse(follows(false, from: (500, 1000), to: (500, 1300), phase: .idle))
        XCTAssertTrue(follows(false, from: (850, 1300), to: (890, 1300), phase: .decelerating))
        XCTAssertTrue(follows(false, from: (850, 1300), to: (890, 1300), phase: .idle, scrolls: true))
    }

    func testSmallScrollUpStaysDisengagedDuringStreamingWithinThreshold() {
        // User scrolls up 10pt from bottom (distance 10 <= threshold 24).
        XCTAssertFalse(follows(true, from: (600, 1000), to: (590, 1000), phase: .idle, scrolls: true))
        // Streaming grows content slightly while still within 24pt of bottom: must stay disengaged.
        XCTAssertFalse(follows(false, from: (590, 1000), to: (590, 1008), phase: .idle))
        XCTAssertFalse(follows(false, from: (590, 1008), to: (590, 1012), phase: .idle, scrolls: true))
        // Continuing to scroll up keeps it disengaged.
        XCTAssertFalse(follows(false, from: (590, 1012), to: (580, 1012), phase: .idle, scrolls: true))
        // Content shrinking into the threshold without user scrolling down does not re-engage.
        XCTAssertFalse(follows(false, from: (580, 1012), to: (580, 995), phase: .idle))
        // Scrolling back down into the threshold re-engages following.
        XCTAssertTrue(follows(false, from: (580, 1012), to: (600, 1012), phase: .idle, scrolls: true))
        XCTAssertTrue(follows(false, from: (580, 1012), to: (600, 1012), phase: .interacting))
    }

    func testShortChatUpwardScrollDoesNotDisengageFollow() {
        XCTAssertFalse(
            OrbitAskScrollFollow.shouldDisengageOnScrollUp(
                scrollingDeltaY: 12, contentHeight: 320, viewportHeight: 400))
        XCTAssertFalse(
            OrbitAskScrollFollow.shouldDisengageOnScrollUp(
                scrollingDeltaY: 12, contentHeight: 402, viewportHeight: 400))
        XCTAssertTrue(
            OrbitAskScrollFollow.shouldDisengageOnScrollUp(
                scrollingDeltaY: 12, contentHeight: 403, viewportHeight: 400))
        XCTAssertFalse(
            OrbitAskScrollFollow.shouldDisengageOnScrollUp(
                scrollingDeltaY: -12, contentHeight: 900, viewportHeight: 400))
    }

    @MainActor
    func testKeeperGlidesInsteadOfSnappingWhenStreamingHeightStallsOrShrinks() {
        let keeper = OrbitAskScrollKeeper()
        let pace = OrbitAskPace()
        keeper.pace = pace
        let openedAt = ContinuousClock.now
        keeper.open(at: openedAt)

        // Establish initial width/height at open time (snaps immediately inside settle window).
        XCTAssertEqual(
            keeper.offset(from: 0, height: 1000, width: 700, room: 400, start: 0, now: openedAt), 600)

        // After the settle window, unchanged or shrinking height while still behind bottom glides smoothly.
        let streaming = openedAt + .seconds(1)
        XCTAssertNil(
            keeper.offset(from: 580, height: 1000, width: 700, room: 400, start: 0, now: streaming))
        XCTAssertTrue(pace.isGliding)

        pace.stopGliding()
        XCTAssertNil(
            keeper.offset(from: 580, height: 995, width: 700, room: 400, start: 0, now: streaming))
        XCTAssertTrue(pace.isGliding)

        // Reflowing width snaps to end and stops gliding.
        XCTAssertEqual(
            keeper.offset(from: 580, height: 995, width: 650, room: 400, start: 0, now: streaming), 595)
        XCTAssertFalse(pace.isGliding)
    }

    @MainActor
    func testKeeperGlideAdvancesSmoothlyWithoutOnePointFloorChatter() {
        let keeper = OrbitAskScrollKeeper()
        let openedAt = ContinuousClock.now
        keeper.open(at: openedAt)
        _ = keeper.offset(from: 0, height: 1000, width: 700, room: 400, start: 0, now: openedAt)

        // At 120 Hz from 20pt behind with zero speed, spring advances smoothly (< 1pt on first frame).
        var offset: CGFloat = 580
        let first = keeper.glide(from: offset, height: 1000, room: 400, start: 0, seconds: 1.0 / 120)
        XCTAssertNotNil(first)
        XCTAssertEqual(first?.continues, true)
        let firstDelta = (first?.offset ?? offset) - offset
        XCTAssertGreaterThan(firstDelta, 0)
        XCTAssertLessThan(firstDelta, 1.0)

        // Advances monotonically and settles flush at end without overshoot or infinite continuation.
        offset = first?.offset ?? offset
        var settled = false
        for _ in 0..<240 {
            guard let step = keeper.glide(from: offset, height: 1000, room: 400, start: 0, seconds: 1.0 / 120) else {
                settled = true
                break
            }
            XCTAssertGreaterThanOrEqual(step.offset, offset)
            XCTAssertLessThanOrEqual(step.offset, 600)
            offset = step.offset
            if !step.continues {
                settled = true
                break
            }
        }
        XCTAssertTrue(settled)
        XCTAssertEqual(offset, 600, accuracy: 0.001)
    }

    @MainActor
    func testStreamingTracksLiveHeightUntilTheReaderTakesOver() throws {
        let keeper = OrbitAskScrollKeeper()
        let pace = OrbitAskPace()
        keeper.pace = pace
        let opened = ContinuousClock.now
        keeper.open(at: opened)
        _ = keeper.offset(from: 0, height: 1000, width: 700, room: 400, start: 0, now: opened)
        let streaming = opened + .seconds(1)
        let first = try XCTUnwrap(
            keeper.offset(from: 600, height: 1020, width: 700, room: 400, start: 0, now: streaming))
        XCTAssertGreaterThan(first, 600)
        XCTAssertLessThan(first, 620)

        // The native document can shrink before its frame notification arrives.
        let pinned = try XCTUnwrap(keeper.glide(from: first, height: 1000, room: 400, start: 0, seconds: 1.0 / 60))
        XCTAssertEqual(pinned.offset, 600)
        XCTAssertTrue(pinned.continues)
        XCTAssertNil(keeper.offset(from: 600, height: 1000, width: 700, room: 400, start: 0, now: streaming))
        XCTAssertTrue(pace.isGliding)

        keeper.follows = false
        XCTAssertFalse(pace.isGliding)
        XCTAssertNil(keeper.glide(from: 580, height: 1040, room: 400, start: 0, seconds: 1.0 / 60))
        XCTAssertNil(keeper.offset(from: 580, height: 1040, width: 700, room: 400, start: 0, now: streaming))
    }

    @MainActor
    func testFreshlyOpenedLongThreadAdoptsDisplayedSlotsAcrossWindow() {
        let turns = (0..<25).map { index in
            BrowserAskTurn(
                id: UUID(),
                prompt: "Prompt \(index)",
                reply: String(repeating: "Reply line \(index).\n", count: 4)
            )
        }
        let places = OrbitAskTurnPlaces()
        let isNew = places.isNewThread(turns)
        XCTAssertTrue(isNew)
        let start = places.visibleStartIndex(for: turns)
        let displayed = turns[start...].enumerated().map { offset, turn -> (id: UUID, slot: OrbitAskTurnPlaces.Slot) in
            let index = start + offset
            let slot = places.displaySlot(
                for: turn, initiallyReal: index >= turns.count - 3, isNewThread: isNew)
            return (turn.id, slot)
        }

        // `sync` runs after initial `body` and must adopt the exact displayed Slot instances.
        places.sync(turns)
        for entry in displayed {
            XCTAssertTrue(
                entry.slot === places.slot(of: entry.id),
                "sync replaced displayed slot for turn \(entry.id)"
            )
        }

        let measured = turns[start...].map { (id: $0.id, height: CGFloat?(300)) }
        let heights = places.arrange(measured, width: 700, spacing: 16)
        let totalHeight = heights.reduce(0, +) + 16 * CGFloat(max(0, heights.count - 1))
        let room: CGFloat = 600
        var offset = max(0, totalHeight - room)
        while offset >= 0 {
            places.look(offset: offset, room: room)
            if offset == 0 { break }
            offset = max(0, offset - room * 0.5)
        }
        for entry in displayed {
            XCTAssertTrue(entry.slot.isReal, "turn \(entry.id) stayed blank after scrolling across window")
        }

        // Expanding to all 25 turns and scrolling through the full transcript realizes every earlier turn too.
        places.loadEarlierTurns()
        let allDisplayed = turns.map {
            (id: $0.id, slot: places.displaySlot(for: $0, initiallyReal: false, isNewThread: false))
        }
        let allMeasured = turns.map { (id: $0.id, height: CGFloat?(300)) }
        let allHeights = places.arrange(allMeasured, width: 700, spacing: 16)
        let fullHeight = allHeights.reduce(0, +) + 16 * CGFloat(max(0, allHeights.count - 1))
        offset = max(0, fullHeight - room)
        while offset >= 0 {
            places.look(offset: offset, room: room)
            if offset == 0 { break }
            offset = max(0, offset - room * 0.5)
        }
        for entry in allDisplayed {
            XCTAssertTrue(entry.slot === places.slot(of: entry.id))
            XCTAssertTrue(entry.slot.isReal, "turn \(entry.id) stayed blank after loading earlier turns")
        }
    }
}
