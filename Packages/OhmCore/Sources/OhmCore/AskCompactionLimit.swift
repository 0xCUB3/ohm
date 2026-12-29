import Foundation

/// How many tokens a chat's context may hold before its agent summarizes it. Without one, each agent goes by the window
/// of the model it runs.
public struct AskCompactionLimit: Hashable, Sendable {
    // MARK: - Static Variables

    public static let storageKey = "ohm.ask.compactThresholdTokens"
    /// The least Claude Code takes.
    private static let minimum = 100_000
    /// Upper sanity bound so malformed preferences or remote requests cannot emit unbounded overrides.
    private static let maximum = 2_000_000
    public static let choices = [200_000, 400_000, 600_000, 850_000].compactMap(Self.init(tokens:))

    // MARK: - Variables

    public let tokens: Int

    // MARK: - Initializers

    /// Nil for no limit: none given, or one too small to work in.
    public init?(tokens: Int?) {
        guard let tokens, tokens >= Self.minimum else { return nil }
        self.tokens = min(tokens, Self.maximum)
    }

    // MARK: - Actions

    /// The one chosen in Settings, or nil for Automatic.
    public static func saved(in defaults: UserDefaults = .standard) -> Self? {
        Self(tokens: defaults.integer(forKey: storageKey))
    }

    /// The limit for a model whose context holds `window` tokens, when that is known and positive.
    public func tokens(in window: Int?) -> Int {
        guard let window, window > 0 else { return tokens }
        return min(tokens, window)
    }
}
