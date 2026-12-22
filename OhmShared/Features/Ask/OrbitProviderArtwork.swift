import SwiftUI

/// The mark of one agent Ask can run, as T3 Code draws it.
struct OrbitProviderArtwork: Hashable, Sendable {
    // MARK: - Static Variables

    static let claude = Self(assetName: "AskProviderClaude", idPrefixes: ["claude"])
    static let codex = Self(assetName: "AskProviderCodex", idPrefixes: ["codex", "openai", "gpt"])
    static let antigravity = Self(assetName: "AskProviderAntigravity", idPrefixes: ["antigravity", "agy"])
    static let cursor = Self(assetName: "AskProviderCursor", idPrefixes: ["cursor"])
    static let openCode = Self(assetName: "AskProviderOpenCode", idPrefixes: ["opencode"])
    static let grok = Self(assetName: "AskProviderGrok", idPrefixes: ["grok"])
    static let fx = Self(assetName: "AskProviderFx", idPrefixes: ["fx"])
    static let kiro = Self(assetName: "AskProviderKiro", idPrefixes: ["kiro"])
    static let muse = Self(assetName: "AskProviderMuse", idPrefixes: ["muse"])
    static let pi = Self(assetName: "AskProviderPi", idPrefixes: ["pi"])
    static let gemini = Self(assetName: "AskProviderGemini", idPrefixes: ["gemini"])
    /// The Agent Client Protocol's own mark, for an agent a person adds by its command.
    static let customACP = Self(assetName: "AskProviderACP", idPrefixes: ["custom"])
    static let all = [
        claude, codex, antigravity, cursor, openCode, grok, fx, kiro, muse, pi, gemini, customACP,
    ]

    // MARK: - Variables

    let assetName: String
    /// What the provider's IDs start with; a second instance adds a suffix, as in `claude-2`.
    private let idPrefixes: [String]

    var image: Image { Image(assetName) }

    // MARK: - Actions - Lookup

    static func matching(providerID: String?) -> Self? {
        guard let id = providerID?.lowercased() else { return nil }
        return all.first { artwork in artwork.idPrefixes.contains { id.hasPrefix($0) } }
    }
}
