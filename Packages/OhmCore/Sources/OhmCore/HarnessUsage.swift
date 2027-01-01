import Foundation

/// The tokens a turn has used and what they cost, as far as its agent says. What it doesn't say is nil, never zero.
public struct HarnessUsage: Sendable, Hashable, Codable {
    // MARK: - Types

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

    // MARK: - Actions

    /// Both together. The cost is known only when both costs are.
    public static func + (one: Self, other: Self) -> Self {
        var sum = one.combined(with: other) { $0 == nil && $1 == nil ? nil : ($0 ?? 0) + ($1 ?? 0) }
        sum.costMicros = one.costMicros.flatMap { cost in other.costMicros.map { cost + $0 } }
        return sum
    }

    public static func total(_ parts: some Sequence<Self>) -> Self {
        parts.reduce(nil) { (sum: Self?, next) in sum.map { $0 + next } ?? next } ?? Self()
    }

    /// What was used since `earlier`.
    public static func - (total: Self, earlier: Self) -> Self {
        total.combined(with: earlier) { count, before in count.map { $0 - (before ?? 0) } }
    }

    /// This with each count that `newer` knows in its place.
    public func updated(by newer: Self) -> Self {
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
