import XCTest

@testable import Ohm

@MainActor
final class BrowserSoftwareUpdateTests: XCTestCase {
    func testPrivateBuildHasNoInheritedUpdateFeedOrSigningKey() throws {
        XCTAssertNil(Bundle.main.object(forInfoDictionaryKey: "SUFeedURL"))
        XCTAssertNil(Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey"))
        XCTAssertEqual(
            Bundle.main.object(forInfoDictionaryKey: "SURequireSignedFeed") as? Bool,
            true
        )
        XCTAssertEqual(
            Bundle.main.object(forInfoDictionaryKey: "SUVerifyUpdateBeforeExtraction") as? Bool,
            true
        )
        XCTAssertEqual(
            Bundle.main.object(forInfoDictionaryKey: "SUEnableAutomaticChecks") as? Bool,
            false
        )
        XCTAssertEqual(
            Bundle.main.object(forInfoDictionaryKey: "SUScheduledCheckInterval")
                as? Double,
            BrowserSoftwareUpdateRefreshCoordinator.minimumAutomaticCheckInterval
        )
        XCTAssertEqual(
            Bundle.main.object(forInfoDictionaryKey: "SUAutomaticallyUpdate") as? Bool,
            false
        )
        // The packaged default follows the branch (Experimental on a branch
        // build, Development or Stable on main); it must always name a
        // channel the app understands, or updates would fall back silently.
        XCTAssertNotNil(
            (Bundle.main.object(forInfoDictionaryKey: "OhmDefaultUpdateChannel") as? String)
                .flatMap(BrowserSoftwareUpdateChannel.named)
        )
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

}
