/// The tokens a turn has used and what they cost, as far as its agent says. A count it doesn't say is unknown, never
/// zero.
public struct HarnessUsage: Sendable, Hashable, Codable, ExpressibleByDictionaryLiteral {
    // MARK: - Types

    public enum Count: String, CodingKey, CaseIterable, Sendable {
        /// Everything the model read, whether or not it came from the cache.
        case inputTokens
        case cacheReadTokens, cacheWriteTokens
        /// Everything the model wrote, its reasoning included.
        case outputTokens
        case reasoningTokens, costMicros
    }

    // MARK: - Static Variables

    /// Zero usage across all counts, used for dispatches refused before starting any agent turn.
    public static let zero: Self = [
        .inputTokens: 0, .cacheReadTokens: 0, .cacheWriteTokens: 0,
        .outputTokens: 0, .reasoningTokens: 0, .costMicros: 0,
    ]

    // MARK: - Variables

    private var counts: [Count: Int] = [:]

    public subscript(_ count: Count) -> Int? {
        get { counts[count] }
        set { counts[count] = newValue }
    }

    // MARK: - Initializers

    public init(dictionaryLiteral counts: (Count, Int)...) { self.counts = Dictionary(uniqueKeysWithValues: counts) }

    /// The counts in `fields` by the `names` an agent gives them, or nil when there are none. `inputHoldsCache` says
    /// that its input already counts what came from the cache or went there.
    public init?(
        _ fields: [String: Any]?, named names: [Count: String], inputHoldsCache: Bool = false, costUSD: Double? = nil
    ) {
        for (count, name) in names { counts[count] = fields?[name] as? Int }
        if !inputHoldsCache {
            let cached = (counts[.cacheReadTokens] ?? 0) + (counts[.cacheWriteTokens] ?? 0)
            counts[.inputTokens]? += cached
        }
        counts[.costMicros] = costUSD.map { Int(($0 * 1_000_000).rounded()) }
        if counts.isEmpty { return nil }
    }

    public init(from decoder: any Decoder) throws {
        let told = try decoder.container(keyedBy: Count.self)
        for count in Count.allCases { counts[count] = try told.decodeIfPresent(Int.self, forKey: count) }
    }

    // MARK: - Actions

    /// What separate turns or runs used together. What one of them doesn't say is unknown of them all.
    public static func total(_ parts: some Collection<Self>) -> Self {
        var total = Self()
        for count in Count.allCases {
            let known = parts.compactMap { $0[count] }
            if known.count == parts.count, !known.isEmpty { total[count] = known.reduce(0, +) }
        }
        return total
    }

    /// What was used since `earlier`, as far as both say.
    public static func - (total: Self, earlier: Self) -> Self {
        var used = total
        for (count, now) in total.counts { used[count] = earlier[count].map { now - $0 } }
        return used
    }

    /// The same turn once `newer` is told of it, which may leave out what was told before.
    public func updated(by newer: Self) -> Self {
        var usage = self
        usage.counts.merge(newer.counts) { $1 }
        return usage
    }

    /// Writes an unknown count as null, so nobody takes it for none.
    public func encode(to encoder: any Encoder) throws {
        var told = encoder.container(keyedBy: Count.self)
        for count in Count.allCases { try told.encode(counts[count], forKey: count) }
    }
}
