import Foundation

/// The tokens a turn has used and what they cost, as far as its agent says. What it doesn't say is nil, never zero.
public struct HarnessUsage: Sendable, Equatable, Encodable {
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

    private enum CodingKeys: CodingKey {
        case inputTokens, cacheReadTokens, cacheWriteTokens, outputTokens, reasoningTokens, costMicros
    }

    // MARK: - Variables

    /// Everything the model read, whether or not it came from the cache.
    public var inputTokens: Int?
    public var cacheReadTokens: Int?
    public var cacheWriteTokens: Int?
    /// Everything the model wrote, its reasoning included.
    public var outputTokens: Int?
    public var reasoningTokens: Int?
    public var costMicros: Int64?

    // MARK: - Initializers

    public init(
        inputTokens: Int? = nil, cacheReadTokens: Int? = nil, cacheWriteTokens: Int? = nil, outputTokens: Int? = nil,
        reasoningTokens: Int? = nil, costMicros: Int64? = nil
    ) {
        (self.inputTokens, self.cacheReadTokens, self.cacheWriteTokens) = (
            inputTokens, cacheReadTokens, cacheWriteTokens
        )
        (self.outputTokens, self.reasoningTokens, self.costMicros) = (outputTokens, reasoningTokens, costMicros)
    }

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

    // MARK: - Actions

    /// Both together. The cost is known only when both costs are.
    static func + (one: Self, other: Self) -> Self {
        var sum = one.combined(with: other) { $0 == nil && $1 == nil ? nil : ($0 ?? 0) + ($1 ?? 0) }
        sum.costMicros = one.costMicros.flatMap { cost in other.costMicros.map { cost + $0 } }
        return sum
    }

    /// What was used since `earlier`.
    static func - (total: Self, earlier: Self) -> Self {
        total.combined(with: earlier) { count, before in count.map { $0 - (before ?? 0) } }
    }

    /// This with each count that `newer` knows in its place.
    func updated(by newer: Self) -> Self {
        var usage = combined(with: newer) { $1 ?? $0 }
        usage.costMicros = newer.costMicros ?? costMicros
        return usage
    }

    /// Writes an unknown count as null, so nobody takes it for none.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(inputTokens, forKey: .inputTokens)
        try container.encode(cacheReadTokens, forKey: .cacheReadTokens)
        try container.encode(cacheWriteTokens, forKey: .cacheWriteTokens)
        try container.encode(outputTokens, forKey: .outputTokens)
        try container.encode(reasoningTokens, forKey: .reasoningTokens)
        try container.encode(costMicros, forKey: .costMicros)
    }

    // MARK: - Helpers

    private func combined(with other: Self, _ merge: (Int?, Int?) -> Int?) -> Self {
        Self(
            inputTokens: merge(inputTokens, other.inputTokens),
            cacheReadTokens: merge(cacheReadTokens, other.cacheReadTokens),
            cacheWriteTokens: merge(cacheWriteTokens, other.cacheWriteTokens),
            outputTokens: merge(outputTokens, other.outputTokens),
            reasoningTokens: merge(reasoningTokens, other.reasoningTokens))
    }
}
