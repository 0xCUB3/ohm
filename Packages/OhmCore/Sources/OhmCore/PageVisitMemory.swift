import Foundation

// MARK: - Since You Left: Implicit Page Visit Memory

/// Lightweight, privacy-respecting structural block fingerprint for a visited page.
/// Only 64-bit hashes are persisted; raw text previews exist transiently during live diffing.
public struct PageBlockFingerprint: Codable, Sendable, Equatable {
    public let hash: UInt64
    public let textPreview: String
    public let selectorHint: String

    public init(hash: UInt64, textPreview: String = "", selectorHint: String = "") {
        self.hash = hash
        self.textPreview = textPreview
        self.selectorHint = selectorHint
    }
}

public struct PageVisitSnapshot: Codable, Sendable, Equatable {
    public let normalizedURL: String
    public var scrollY: Double
    public var viewportHeight: Double
    public var visitedAt: Date
    /// Compact 64-bit hashes of content blocks seen on the page (zero raw page text persisted).
    public var blockHashes: [UInt64]

    public init(
        normalizedURL: String,
        scrollY: Double,
        viewportHeight: Double,
        visitedAt: Date = Date(),
        blockHashes: [UInt64]
    ) {
        self.normalizedURL = normalizedURL
        self.scrollY = scrollY
        self.viewportHeight = viewportHeight
        self.visitedAt = visitedAt
        self.blockHashes = blockHashes
    }

    private enum CodingKeys: String, CodingKey {
        case normalizedURL, scrollY, viewportHeight, visitedAt, blockHashes, blocks
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        normalizedURL = try c.decode(String.self, forKey: .normalizedURL)
        scrollY = try c.decodeIfPresent(Double.self, forKey: .scrollY) ?? 0
        viewportHeight = try c.decodeIfPresent(Double.self, forKey: .viewportHeight) ?? 0
        visitedAt = try c.decodeIfPresent(Date.self, forKey: .visitedAt) ?? Date()
        if let hashes = try c.decodeIfPresent([UInt64].self, forKey: .blockHashes) {
            blockHashes = hashes
        } else if let legacy = try c.decodeIfPresent([PageBlockFingerprint].self, forKey: .blocks) {
            blockHashes = legacy.map(\.hash)
        } else {
            blockHashes = []
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(normalizedURL, forKey: .normalizedURL)
        try c.encode(scrollY, forKey: .scrollY)
        try c.encode(viewportHeight, forKey: .viewportHeight)
        try c.encode(visitedAt, forKey: .visitedAt)
        try c.encode(blockHashes, forKey: .blockHashes)
    }
}

public struct PageVisitDiff: Sendable, Equatable {
    public let addedOrChangedBlocks: [PageBlockFingerprint]
    public let previousScrollY: Double?
    public let previousVisitedAt: Date

    public var isMeaningful: Bool {
        !addedOrChangedBlocks.isEmpty || (previousScrollY ?? 0) >= 240
    }

    public func relativeAgeLabel(now: Date = Date()) -> String {
        let seconds = max(0, now.timeIntervalSince(previousVisitedAt))
        if seconds < 90 { return "a moment ago" }
        let minutes = Int(seconds / 60)
        if minutes < 60 { return "\(minutes)m ago" }
        let hours = Int(seconds / 3600)
        if hours < 48 { return "\(hours)h ago" }
        let days = Int(seconds / 86400)
        return "\(days)d ago"
    }
}

/// Bounded local visit memory powering "Since You Left" across normal Spaces.
/// Scoped by profile ID so separate profiles never diff against each other, stores hashes only (no page text PII),
/// strips secret query parameters, preserves SPA hash routes, and is strictly bypassed in Private Spaces.
public struct PageVisitMemoryStore: Codable, Sendable, Equatable {
    public private(set) var snapshotsByURL: [String: PageVisitSnapshot] = [:]

    public static let maxStoredURLs = 180
    public static let maxBlocksPerPage = 160

    private static let allowedQueryKeys: Set<String> = [
        "v", "q", "id", "page", "tab", "p", "ref", "issue", "pr", "item", "s", "sort", "filter", "branch"
    ]

    public init(snapshotsByURL: [String: PageVisitSnapshot] = [:]) {
        self.snapshotsByURL = snapshotsByURL
    }

    /// Normalizes a URL for visit memory & Live Watch alignment:
    /// - strips `www.`
    /// - keeps only safe non-secret resource query keys (drops tokens, auth, tracking params)
    /// - preserves SPA hash routes (`#/…`, `#inbox…`, `#sent`, `#thread…`, `#pull…`) while dropping plain anchor jumps.
    public static func normalizeURL(_ raw: String) -> String? {
        guard var components = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let rawHost = components.host?.lowercased(), !rawHost.isEmpty else {
            return nil
        }
        components.scheme = scheme
        components.host = rawHost.hasPrefix("www.") ? String(rawHost.dropFirst(4)) : rawHost

        // Keep SPA route-style fragments (e.g. Gmail `#inbox/FMfcg...`, `#sent`, `#/issues/12`), drop anchor jumps.
        if let frag = components.fragment, !frag.isEmpty {
            let isRouteFragment = frag.hasPrefix("/")
                || frag.contains("/")
                || ["inbox", "sent", "drafts", "starred", "all", "spam", "trash"].contains(frag.lowercased())
            if !isRouteFragment {
                components.fragment = nil
            }
        } else {
            components.fragment = nil
        }

        // Only keep safe, non-secret resource query parameters.
        if let items = components.queryItems {
            let filtered = items
                .filter { Self.allowedQueryKeys.contains($0.name.lowercased()) }
                .sorted { $0.name < $1.name }
            components.queryItems = filtered.isEmpty ? nil : filtered
        }
        while components.path.count > 1 && components.path.hasSuffix("/") {
            components.path.removeLast()
        }
        return components.string
    }

    public static func snapshotKey(urlString: String, profileID: UUID? = nil) -> String? {
        guard let norm = normalizeURL(urlString) else { return nil }
        guard let profileID else { return norm }
        return "\(profileID.uuidString)|\(norm)"
    }

    /// Computes FNV-1a 64-bit hash of whitespace-normalized, volatile-noise-scrubbed text so
    /// `"3h"`, `"2 weeks ago"`, `"142 points"`, `"12K views"` churn never triggers false-positive washes.
    public static func stableBlockHash(_ rawText: String) -> UInt64? {
        let cleaned = scrubVolatileNoise(rawText)
        guard cleaned.count >= 14 else { return nil }
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in cleaned.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return hash
    }

    public static func scrubVolatileNoise(_ raw: String) -> String {
        let collapsed = raw
            .lowercased()
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return collapsed
            // "3 minutes ago", "2 weeks ago", "an hour ago", "a minute ago", "just now", "yesterday"
            .replacingOccurrences(
                of: #"\b(?:\d+|a|an)\s*(?:sec(?:ond)?s?|min(?:ute)?s?|hrs?|hours?|days?|weeks?|months?|years?)\s+ago\b"#,
                with: "",
                options: .regularExpression
            )
            .replacingOccurrences(of: #"\b(?:just now|yesterday)\b"#, with: "", options: .regularExpression)
            // Compact relative times ("3h", "12m", "4d", "2w")
            .replacingOccurrences(of: #"\b\d+\s*[smhdw]\b"#, with: "", options: .regularExpression)
            // Live counters ("142 points", "88 comments", "12.4k views", "321 likes", "5 replies")
            .replacingOccurrences(
                of: #"\b\d+(?:[.,]\d+)?[km]?\s*(?:points?|pts?|comments?|replies?|views?|likes?|retweets?|reposts?|upvotes?|online|viewing|watching)\b"#,
                with: "",
                options: .regularExpression
            )
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Compares a revisited page against the stored snapshot for `(profileID, url)`.
    /// Always returns `nil` for Private Spaces, first visits, or immediate reloads (< `minimumElapsedSeconds`).
    public func diffAgainstPrevious(
        urlString: String,
        currentBlocks: [(text: String, selectorHint: String)],
        isPrivate: Bool,
        profileID: UUID? = nil,
        now: Date = Date(),
        minimumElapsedSeconds: TimeInterval = 45
    ) -> PageVisitDiff? {
        guard !isPrivate,
              let key = Self.snapshotKey(urlString: urlString, profileID: profileID),
              let prior = snapshotsByURL[key] ?? (profileID != nil ? Self.normalizeURL(urlString).flatMap { snapshotsByURL[$0] } : nil) else {
            return nil
        }
        let elapsed = now.timeIntervalSince(prior.visitedAt)
        guard elapsed >= minimumElapsedSeconds else { return nil }

        let priorHashes = Set(prior.blockHashes)
        var added: [PageBlockFingerprint] = []
        var seenAddedHashes: Set<UInt64> = []

        // Require at least 3 prior blocks so a half-loaded previous visit doesn't paint the entire page.
        if priorHashes.count >= 3 {
            for item in currentBlocks.prefix(Self.maxBlocksPerPage) {
                guard let hash = Self.stableBlockHash(item.text),
                      !priorHashes.contains(hash),
                      seenAddedHashes.insert(hash).inserted else {
                    continue
                }
                let preview = String(item.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(96))
                added.append(PageBlockFingerprint(hash: hash, textPreview: preview, selectorHint: item.selectorHint))
            }
            // If >75% of the page changed (e.g. completely different feed/frontpage), suppress full-page wash noise.
            let totalValid = max(1, currentBlocks.prefix(Self.maxBlocksPerPage).compactMap { Self.stableBlockHash($0.text) }.count)
            if Double(added.count) / Double(totalValid) > 0.75 {
                added.removeAll()
            }
        }

        let scrollResume: Double? = prior.scrollY >= 240 ? prior.scrollY : nil
        let diff = PageVisitDiff(
            addedOrChangedBlocks: Array(added.prefix(18)),
            previousScrollY: scrollResume,
            previousVisitedAt: prior.visitedAt
        )
        return diff.isMeaningful ? diff : nil
    }

    /// Records the user's current view of a page on leave (tab switch, navigation away, close, window resign).
    /// Strictly a no-op in Private Spaces. Stores hashes only (never raw page text).
    public mutating func recordVisit(
        urlString: String,
        scrollY: Double,
        viewportHeight: Double,
        blocks: [(text: String, selectorHint: String)],
        isPrivate: Bool,
        profileID: UUID? = nil,
        preserveMaxScroll: Bool = true,
        visitedAt: Date = Date()
    ) {
        guard !isPrivate,
              let key = Self.snapshotKey(urlString: urlString, profileID: profileID),
              let norm = Self.normalizeURL(urlString) else { return }
        var hashes: [UInt64] = []
        var seen: Set<UInt64> = []
        for item in blocks.prefix(Self.maxBlocksPerPage) {
            guard let hash = Self.stableBlockHash(item.text), seen.insert(hash).inserted else { continue }
            hashes.append(hash)
        }
        guard !hashes.isEmpty || scrollY >= 240 else { return }

        let existingScroll = snapshotsByURL[key]?.scrollY ?? 0
        let effectiveScroll: Double
        if preserveMaxScroll, scrollY < 100, existingScroll >= 240 {
            // Never let a top-of-page bounce erase a genuine reading depth.
            effectiveScroll = existingScroll
        } else {
            effectiveScroll = max(0, scrollY)
        }

        snapshotsByURL[key] = PageVisitSnapshot(
            normalizedURL: norm,
            scrollY: effectiveScroll,
            viewportHeight: max(0, viewportHeight),
            visitedAt: visitedAt,
            blockHashes: hashes
        )
        if snapshotsByURL.count > Self.maxStoredURLs {
            let overflow = snapshotsByURL.count - Self.maxStoredURLs
            let oldestKeys = snapshotsByURL
                .sorted { $0.value.visitedAt < $1.value.visitedAt }
                .prefix(overflow)
                .map(\.key)
            for k in oldestKeys { snapshotsByURL.removeValue(forKey: k) }
        }
    }

    public mutating func remove(urlString: String, profileID: UUID? = nil) {
        if let key = Self.snapshotKey(urlString: urlString, profileID: profileID) {
            snapshotsByURL.removeValue(forKey: key)
        }
        if let norm = Self.normalizeURL(urlString) {
            snapshotsByURL.removeValue(forKey: norm)
        }
    }

    public mutating func clear(profileID: UUID) {
        let prefix = "\(profileID.uuidString)|"
        snapshotsByURL = snapshotsByURL.filter { !$0.key.hasPrefix(prefix) }
    }

    public mutating func clearAll() {
        snapshotsByURL.removeAll()
    }
}

// MARK: - Live Watch Value Delta & Optional Condition Formatting

/// Compact glanceable badge shown directly on a watched sidebar tab row.
public struct TabWatchBadge: Codable, Sendable, Hashable {
    public enum State: String, Codable, Sendable, Hashable {
        case watching
        case changed
        case stale
    }

    public enum Polarity: String, Codable, Sendable, Hashable {
        case neutral
        case favorable
        case unfavorable
    }

    public var state: State
    public var text: String
    public var condition: String?
    public var selector: String?
    public var polarity: Polarity

    public init(
        state: State,
        text: String,
        condition: String? = nil,
        selector: String? = nil,
        polarity: Polarity = .neutral
    ) {
        self.state = state
        self.text = text
        self.condition = condition
        self.selector = selector
        self.polarity = polarity
    }
}

public enum WatchDeltaFormatter {
    private enum ParsedCondition {
        case lessThan(Double, currencyAnchored: Bool)
        case lessOrEqual(Double, currencyAnchored: Bool)
        case greaterThan(Double, currencyAnchored: Bool)
        case greaterOrEqual(Double, currencyAnchored: Bool)
        case notContains(String)
        case contains(String)
    }

    /// Formats a real, glanceable delta pill (`"$412 ↓38"`, `"failing → passing"`, `"14/14 ✓"`) instead of generic `"Changed"`.
    public static func format(previous: String?, current: String?) -> String? {
        guard let rawCurrent = current?.trimmingCharacters(in: .whitespacesAndNewlines), !rawCurrent.isEmpty else {
            return nil
        }
        let currShort = compactToken(rawCurrent)
        guard let rawPrev = previous?.trimmingCharacters(in: .whitespacesAndNewlines), !rawPrev.isEmpty, rawPrev != rawCurrent else {
            return currShort
        }

        let preferCurrency = containsCurrency(rawCurrent) || containsCurrency(rawPrev)
        if let prevNum = parseNumber(rawPrev, preferCurrency: preferCurrency),
           let currNum = parseNumber(rawCurrent, preferCurrency: preferCurrency) {
            let delta = currNum.value - prevNum.value
            if abs(delta) >= 0.005 {
                let arrow = delta < 0 ? "↓" : "↑"
                let absDelta = formatNumber(abs(delta))
                let currFormatted = "\(currNum.prefix)\(formatNumber(currNum.value))\(currNum.suffix)"
                return "\(currFormatted) \(arrow)\(absDelta)"
            }
        }

        let prevShort = compactToken(rawPrev, limit: 12)
        let nextShort = compactToken(rawCurrent, limit: 12)
        if prevShort.caseInsensitiveCompare(nextShort) != .orderedSame {
            return "\(prevShort) → \(nextShort)"
        }
        return currShort
    }

    /// Evaluates optional user watch conditions such as `"under $400"`, `"drops below 400"`, `"<= 400"`, `"above 90%"`, `"contains passed"`, `"not sold out"`, `"in stock"`.
    public static func matchesCondition(_ condition: String?, value: String?) -> Bool {
        guard let rawCond = condition?.trimmingCharacters(in: .whitespacesAndNewlines), !rawCond.isEmpty else {
            return true
        }
        guard let rawVal = value?.trimmingCharacters(in: .whitespacesAndNewlines), !rawVal.isEmpty else {
            return false
        }
        guard let parsed = parseCondition(rawCond) else {
            return matchesPositiveSubstring(needle: rawCond.lowercased(), in: rawVal.lowercased())
        }
        switch parsed {
        case .lessThan(let threshold, let currencyAnchored):
            guard let current = parseNumber(rawVal, preferCurrency: currencyAnchored)?.value else { return false }
            return current < threshold
        case .lessOrEqual(let threshold, let currencyAnchored):
            guard let current = parseNumber(rawVal, preferCurrency: currencyAnchored)?.value else { return false }
            return current <= threshold
        case .greaterThan(let threshold, let currencyAnchored):
            guard let current = parseNumber(rawVal, preferCurrency: currencyAnchored)?.value else { return false }
            return current > threshold
        case .greaterOrEqual(let threshold, let currencyAnchored):
            guard let current = parseNumber(rawVal, preferCurrency: currencyAnchored)?.value else { return false }
            return current >= threshold
        case .notContains(let target):
            return !target.isEmpty && !rawVal.lowercased().contains(target)
        case .contains(let target):
            return !target.isEmpty && matchesPositiveSubstring(needle: target, in: rawVal.lowercased())
        }
    }

    /// Computes badge polarity so alerts like `"$412 ↑38"` or `"passing → failing"` aren't blindly painted emerald green.
    public static func polarity(condition: String?, previous: String?, current: String?) -> TabWatchBadge.Polarity {
        if let condition, !condition.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return matchesCondition(condition, value: current) ? .favorable : .unfavorable
        }
        guard let curr = current?.lowercased() else { return .neutral }
        if curr.contains("failing") || curr.contains("failed") || curr.contains("error") || curr.contains("sold out") || curr.contains("out of stock") {
            return .unfavorable
        }
        if curr.contains("passing") || curr.contains("passed") || curr.contains("in stock") || curr.contains("available") {
            if !curr.contains("not in stock") && !curr.contains("unavailable") {
                return .favorable
            }
        }
        if let prev = previous, containsCurrency(curr) || containsCurrency(prev),
           let p = parseNumber(prev, preferCurrency: true)?.value,
           let c = parseNumber(curr, preferCurrency: true)?.value {
            if c < p { return .favorable }
            if c > p { return .unfavorable }
        }
        return .neutral
    }

    private static func parseCondition(_ raw: String) -> ParsedCondition? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for lead in ["when it's ", "when its ", "when ", "if it's ", "if ", "drops ", "falls ", "goes ", "rises ", "is "] {
            if s.hasPrefix(lead) {
                s = String(s.dropFirst(lead.count)).trimmingCharacters(in: .whitespaces)
            }
        }
        let hasCurrency = containsCurrency(s)

        // Check `<=` / `>=` BEFORE `<` / `>`!
        for prefix in ["<=", "at most ", "no more than "] {
            if s.hasPrefix(prefix), let n = parseNumber(String(s.dropFirst(prefix.count)), preferCurrency: hasCurrency)?.value {
                return .lessOrEqual(n, currencyAnchored: hasCurrency)
            }
        }
        for prefix in [">=", "at least ", "no less than "] {
            if s.hasPrefix(prefix), let n = parseNumber(String(s.dropFirst(prefix.count)), preferCurrency: hasCurrency)?.value {
                return .greaterOrEqual(n, currencyAnchored: hasCurrency)
            }
        }
        for prefix in ["<", "under ", "below ", "less than "] {
            if s.hasPrefix(prefix), let n = parseNumber(String(s.dropFirst(prefix.count)), preferCurrency: hasCurrency)?.value {
                return .lessThan(n, currencyAnchored: hasCurrency)
            }
        }
        for prefix in [">", "above ", "over ", "more than ", "greater than "] {
            if s.hasPrefix(prefix), let n = parseNumber(String(s.dropFirst(prefix.count)), preferCurrency: hasCurrency)?.value {
                return .greaterThan(n, currencyAnchored: hasCurrency)
            }
        }
        if s.hasPrefix("not ") {
            let target = String(s.dropFirst(4)).trimmingCharacters(in: .whitespaces)
            return target.isEmpty ? nil : .notContains(target)
        }
        if s.hasPrefix("contains ") {
            let target = String(s.dropFirst(9)).trimmingCharacters(in: .whitespaces)
            return target.isEmpty ? nil : .contains(target)
        }
        return .contains(s)
    }

    private static func matchesPositiveSubstring(needle: String, in haystack: String) -> Bool {
        guard let range = haystack.range(of: needle) else { return false }
        let before = haystack[haystack.startIndex..<range.lowerBound]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        for neg in ["not", "no", "out of", "no longer", "never", "un"] {
            if before.hasSuffix(neg) {
                return false
            }
        }
        return true
    }

    private static func containsCurrency(_ text: String) -> Bool {
        text.contains("$") || text.contains("€") || text.contains("£") || text.contains("¥")
    }

    private static func compactToken(_ raw: String, limit: Int = 20) -> String {
        let singleLine = raw.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        if singleLine.count <= limit { return singleLine }
        return String(singleLine.prefix(max(1, limit - 1))) + "…"
    }

    private static func parseNumber(_ text: String, preferCurrency: Bool) -> (prefix: String, value: Double, suffix: String)? {
        if preferCurrency {
            // Currency-anchored match avoids grabbing "-20%" or "Only 3 left" before "$79.99"!
            let currencyPattern = #"([$€£¥])\s*(\d[\d,]*(?:\.\d+)?)\s*([kKmM])?"#
            if let hit = firstNumericMatch(pattern: currencyPattern, in: text, prefixGroup: 1, numGroup: 2, scaleGroup: 3, suffixGroup: nil) {
                return hit
            }
        }
        // Fallback: skip percentage discounts like "-20%" when looking for a plain threshold unless condition expects %.
        let generalPattern = #"([$€£¥])?\s*(-?\d[\d,]*(?:\.\d+)?)\s*([kKmM])?(%)?"#
        return firstNumericMatch(pattern: generalPattern, in: text, prefixGroup: 1, numGroup: 2, scaleGroup: 3, suffixGroup: 4)
    }

    private static func firstNumericMatch(
        pattern: String,
        in text: String,
        prefixGroup: Int?,
        numGroup: Int,
        scaleGroup: Int?,
        suffixGroup: Int?
    ) -> (prefix: String, value: Double, suffix: String)? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let numRange = Range(match.range(at: numGroup), in: text) else {
            return nil
        }
        let cleanNum = text[numRange].replacingOccurrences(of: ",", with: "")
        guard var value = Double(cleanNum) else { return nil }
        if let sg = scaleGroup, let sr = Range(match.range(at: sg), in: text) {
            let unit = text[sr].lowercased()
            if unit == "k" { value *= 1_000 }
            else if unit == "m" { value *= 1_000_000 }
        }
        let prefix = prefixGroup.flatMap { Range(match.range(at: $0), in: text).map { String(text[$0]) } } ?? ""
        let suffix = suffixGroup.flatMap { Range(match.range(at: $0), in: text).map { String(text[$0]) } } ?? ""
        return (prefix, value, suffix)
    }

    private static func formatNumber(_ value: Double) -> String {
        if abs(value.rounded() - value) < 0.005 {
            return String(Int(value.rounded()))
        }
        return String(format: "%.2f", value)
    }
}
