import Foundation
import OhmPageProbe

/// The isolated-world bridge that watches a page for bot checks and drives
/// their checkboxes, image grids, audio challenges and text CAPTCHAs.
@MainActor
enum BrowserChallengeContentBridge {
    // MARK: - Static Variables

    static let messageHandlerName = "ohmChallenge"
    static let source: String = ProbeScript.captchaChallengeScript
    static let answerBody = "globalThis.__ohmChallengeAnswer?.(id, value); return true;"
}
