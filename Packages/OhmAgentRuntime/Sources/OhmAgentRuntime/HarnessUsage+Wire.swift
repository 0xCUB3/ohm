import Foundation
import OhmCore

/// Reads the counts an agent sends.
extension HarnessUsage {
    // MARK: - Types

    /// How one agent spells its counts.
    struct Spelling: Sendable {
        static let claude = Spelling(
            input: "input_tokens", cacheRead: "cache_read_input_tokens", cacheWrite: "cache_creation_input_tokens",
            output: "output_tokens")
        static let codex = Spelling(
            input: "inputTokens", cacheRead: "cachedInputTokens", cacheWrite: "cacheWriteInputTokens",
            output: "outputTokens", reasoning: "reasoningOutputTokens", inputHoldsCache: true)
        static let codexExec = Spelling(
            input: "input_tokens", cacheRead: "cached_input_tokens", cacheWrite: "cache_write_input_tokens",
            output: "output_tokens", reasoning: "reasoning_output_tokens", inputHoldsCache: true)
        static let acp = Spelling(
            input: "inputTokens", cacheRead: "cachedReadTokens", cacheWrite: "cachedWriteTokens",
            output: "outputTokens", reasoning: "thoughtTokens")
        static let pi = Spelling(input: "input", cacheRead: "cacheRead", cacheWrite: "cacheWrite", output: "output")

        let input: String
        let cacheRead: String
        let cacheWrite: String
        let output: String
        var reasoning: String?
        /// Whether the input it counts already holds what came from the cache or went there.
        var inputHoldsCache = false
    }

    // MARK: - Initializers

    /// The counts in `fields`, or nil when there are none.
    init?(_ fields: [String: Any]?, as spelling: Spelling, costUSD: Double? = nil) {
        func count(_ name: String?) -> Int? { name.flatMap { fields?[$0] as? Int } }
        let (read, written) = (count(spelling.cacheRead), count(spelling.cacheWrite))
        self.init(
            inputTokens: count(spelling.input).map {
                spelling.inputHoldsCache ? $0 : $0 + (read ?? 0) + (written ?? 0)
            },
            cacheReadTokens: read, cacheWriteTokens: written, outputTokens: count(spelling.output),
            reasoningTokens: count(spelling.reasoning),
            costMicros: costUSD.map { Int64(($0 * 1_000_000).rounded()) })
        if self == HarnessUsage() { return nil }
    }
}
