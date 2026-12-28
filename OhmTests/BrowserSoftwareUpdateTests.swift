import XCTest

@testable import Ohm

@MainActor
final class BrowserSoftwareUpdateTests: XCTestCase {
    func testUpdatesComeSignedFromOhmsOwnFeed() throws {
        let info = try XCTUnwrap(Bundle.main.infoDictionary)
        XCTAssertEqual(
            info["SUFeedURL"] as? String,
            "https://raw.githubusercontent.com/0xCUB3/ohm/updates/appcast-experimental.xml")
        XCTAssertNotNil(info["SUPublicEDKey"])
        XCTAssertEqual(info["SURequireSignedFeed"] as? Bool, true)
        XCTAssertEqual(info["SUVerifyUpdateBeforeExtraction"] as? Bool, true)
        XCTAssertEqual(
            info["SUScheduledCheckInterval"] as? Double,
            BrowserSoftwareUpdateRefreshCoordinator.minimumAutomaticCheckInterval)
    }

    func testReplacingABuildKeepsTheSelectedChannel() {
        let suiteName = "BrowserSoftwareUpdateTests.\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: suiteName)!
        defer { preferences.removePersistentDomain(forName: suiteName) }

        let replacements: [(selected: BrowserSoftwareUpdateChannel, packaged: BrowserSoftwareUpdateChannel)] = [
            (.nightly, .stable),
            (.development, .stable),
            (.stable, .development),
        ]
        for (selected, packaged) in replacements {
            let original = BrowserSoftwareUpdateService(
                isEnabled: false, preferences: preferences, defaultChannel: selected)
            original.channel = selected

            let replacement = BrowserSoftwareUpdateService(
                isEnabled: false, preferences: preferences, defaultChannel: packaged)
            XCTAssertEqual(replacement.channel, selected)
            XCTAssertEqual(
                preferences.string(forKey: BrowserSoftwareUpdateService.channelPreferenceKey), selected.name)
        }
    }

    func testExperimentalChoiceFallsBackWhenTheReplacementNoLongerOffersIt() {
        let suiteName = "BrowserSoftwareUpdateTests.\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: suiteName)!
        defer { preferences.removePersistentDomain(forName: suiteName) }
        let experimental = BrowserSoftwareUpdateService(
            isEnabled: false, preferences: preferences, defaultChannel: .experimental)
        XCTAssertEqual(experimental.channel, .experimental)
        XCTAssertNil(preferences.string(forKey: BrowserSoftwareUpdateService.channelPreferenceKey))
        experimental.channel = .experimental

        let replacement = BrowserSoftwareUpdateService(
            isEnabled: false, preferences: preferences, defaultChannel: .development)
        XCTAssertEqual(replacement.channel, .development)
        XCTAssertFalse(replacement.offeredChannels.contains(.experimental))
    }

    func testOnlyANewerReleaseReplacesTheRunningOne() {
        typealias Release = BrowserSoftwareUpdateService.Release
        let running = Release(version: "0.11.165", build: "167")
        let offers: [(version: String, build: String, isNewer: Bool)] = [
            ("0.11.165", "168", true),
            ("0.11.166", "168", true),
            ("0.11.165", "167", false),
            ("0.11.165", "166", false),
            ("0.11.164", "168", false),
            ("0.11.166", "166", false),
            // A build that is no number leaves the version to decide.
            ("0.11.166", "beta", true),
            ("0.11.165", "beta", false),
            ("0.11.164", "beta", false),
        ]
        for offer in offers {
            XCTAssertEqual(
                Release(version: offer.version, build: offer.build).isNewer(than: running), offer.isNewer,
                "\(offer.version) (\(offer.build))")
        }
    }
}
