import XCTest

@testable import Ohm

/// What the compact strip keeps usable when it is crowded: the tab with the address, the tabs beside it, and each button
/// clear of the next.
@MainActor
final class OrbitCompactStripTests: XCTestCase {
    // MARK: - Tests

    func testACrowdedStripScrollsRatherThanTakeTheSelectedTabsMinimum() {
        let crowded = widths(members: [1, 4], available: 350, selectedMinimum: 128)
        XCTAssertGreaterThanOrEqual(crowded[0], 128)
        XCTAssertGreaterThan(crowded.reduce(0, +), 350, "The strip scrolls once the minimums need more than there is")

        let roomy = widths(members: [1, 4, 1], available: 700, selectedMinimum: 233)
        XCTAssertEqual(roomy[0], 233)
        XCTAssertEqual(roomy.reduce(0, +) + 2, 700, accuracy: 0.01, "The other tabs share what is left")
    }

    func testAnOpenAgentTabOrPinLeavesTheOtherTabsAPlace() throws {
        for room in stride(from: CGFloat(256), through: 1_200, by: 1) {
            for (pins, isPinOpen) in [(2, false), (3, true), (0, false)] {
                let plan = OrbitCompactStripPlan(
                    room: room, center: room / 2, tabWidth: 280, pinCount: pins, isPinOpen: isPinOpen, tabCount: 3,
                    agentsWidth: OrbitAgentTabsButton.width, isAgentOpen: !isPinOpen)
                let tabs = try XCTUnwrap(plan.tabs)
                let viewport =
                    tabs.upperBound - tabs.lowerBound - OrbitAgentTabsButton.width
                    - (isPinOpen ? 0 : plan.openWidth) - 2 * OrbitCompactTabLayout.inset
                XCTAssertGreaterThanOrEqual(viewport, OrbitCompactTabLayout.minimumWidth, "\(room), \(pins) pins")
                XCTAssertGreaterThanOrEqual(plan.openWidth, 80, "\(room), \(pins) pins")
            }
        }
    }

    /// A click meant to mute a tab must never close it.
    func testTheCloseAndMuteButtonsNeverShareAPoint() {
        for width in stride(from: OrbitCompactTabLayout.minimumWidth, through: 400, by: 0.5) {
            for title in stride(from: CGFloat(5), through: 400, by: 15) {
                let tab = OrbitCompactTabLayout.listed(width: width, title: title, hasAudio: true)
                guard let audio = tab.audio else { return XCTFail("A tab that plays always has its speaker") }
                XCTAssertTrue(audio.lowerBound >= 0 && audio.upperBound <= width, "\(width)")
                if let close = tab.close { XCTAssertLessThanOrEqual(close.upperBound, audio.lowerBound, "\(width)") }
                if let room = tab.titleWidth {
                    XCTAssertLessThanOrEqual(tab.titleLeading + room, audio.lowerBound, "\(width), \(title)")
                }
            }
        }
    }

    // MARK: - Actions - Fixtures

    private func widths(members: [Int], available: CGFloat, selectedMinimum: CGFloat) -> [CGFloat] {
        OrbitTabStripLayout.itemWidths(
            entryMemberCounts: members, availableWidth: available, minimumWidth: OrbitCompactTabLayout.minimumWidth,
            splitMemberMinimumWidth: 76, heldCount: nil, selectedMinimum: selectedMinimum, selectedIndex: 0)
    }
}
