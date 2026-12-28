import Foundation
import OhmPageProbe

/// The isolated-world bridge that watches a page for verification challenges and drives
/// their checkboxes, image grids, audio challenges and text prompts.
@MainActor
enum BrowserChallengeContentBridge {
    // MARK: - Static Variables

    static let messageHandlerName = "ohmChallenge"
    static let source: String = ProbeScript.challengeScript
    static let answerBody = "globalThis.__ohmChallengeAnswer?.(id, value); return true;"
}
