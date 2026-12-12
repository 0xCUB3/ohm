import Foundation

// MARK: - 1. Answers That Point (Extractive Local Passage Locator for ⌘F)

public struct PointedPassageMatch: Sendable, Equatable {
    public let index: Int
    public let score: Double
    public let excerpt: String

    public init(index: Int, score: Double, excerpt: String) {
        self.index = index
        self.score = score
        self.excerpt = excerpt
    }
}

/// Fast, purely extractive passage ranker for `⌘F` question queries ("is shipping free", "what's the retry limit").
/// Generates zero prose, runs entirely on-device in <1 ms, and only points at real sentences on the page.
public enum PointingPassageRanker {
    private static let stopWords: Set<String> = [
        "a", "an", "and", "are", "as", "at", "be", "by", "can", "do", "does", "for", "from",
        "how", "i", "if", "in", "is", "it", "me", "my", "of", "on", "or", "our", "so", "that",
        "the", "their", "them", "there", "these", "this", "to", "us", "was", "we", "what",
        "when", "where", "which", "who", "why", "will", "with", "would", "you", "your"
    ]

    private static let questionStarters: Set<String> = [
        "what", "what's", "whats", "when", "where", "who", "why", "how",
        "is", "are", "does", "do", "can", "could", "will", "should", "has", "have", "any"
    ]

    /// True ONLY when a 0-literal-hit `⌘F` query is clearly a question (`?` or leading question word).
    /// Never hijacks ordinary literal searches, names ("john smith"), typos ("free shpping"), or error codes.
    public static func isQuestionOrIntentQuery(_ raw: String, literalMatchCount: Int) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4, literalMatchCount == 0 else { return false }
        if trimmed.hasSuffix("?") { return true }
        let words = trimmed.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" }).map(String.init)
        guard words.count >= 2, let first = words.first else { return false }
        return questionStarters.contains(first)
    }

    /// Ranks extracted page passages against `query` using BM25 + exact phrase bonus + numeric/answer-cue boost.
    /// Requires multi-term coverage when the query has 2+ content terms so single-word coincidence ("john") never
    /// false-matches an unrelated paragraph ("John Appleseed").
    public static func rank(
        query: String,
        passages: [(index: Int, text: String)],
        limit: Int = 5
    ) -> [PointedPassageMatch] {
        let queryTerms = tokenize(query)
        guard !queryTerms.isEmpty, !passages.isEmpty else { return [] }

        let wantsNumber = query.lowercased().contains("limit")
            || query.lowercased().contains("cost")
            || query.lowercased().contains("price")
            || query.lowercased().contains("how many")
            || query.lowercased().contains("how much")
            || query.lowercased().contains("how long")
            || query.lowercased().contains("days")
            || query.lowercased().contains("rate")
            || query.lowercased().contains("size")
            || query.lowercased().contains("timeout")

        let docs: [(index: Int, text: String, tokens: [String], lower: String)] = passages.map {
            let lower = $0.text.lowercased()
            return ($0.index, $0.text, tokenize(lower), lower)
        }
        let docCount = Double(docs.count)
        let avgDocLen = max(1.0, Double(docs.reduce(0) { $0 + $1.tokens.count }) / docCount)

        // Document frequency per stemmed query term.
        let stemmedQuery = queryTerms.map(lightStem)
        let uniqueStems = Array(Set(stemmedQuery))
        var df: [String: Int] = [:]
        for doc in docs {
            let docStems = Set(doc.tokens.map(lightStem))
            for stem in uniqueStems where docStems.contains(stem) {
                df[stem, default: 0] += 1
            }
        }

        let k1 = 1.4
        let b = 0.65
        let normalizedPhrase = queryTerms.joined(separator: " ")
        let minMatchedTerms = uniqueStems.count >= 2 ? 2 : 1

        var matches: [PointedPassageMatch] = []
        for doc in docs {
            guard !doc.tokens.isEmpty else { continue }
            var tf: [String: Int] = [:]
            for tok in doc.tokens {
                tf[lightStem(tok), default: 0] += 1
            }

            var score = 0.0
            var matchedUnique = 0
            for stem in uniqueStems {
                guard let freq = tf[stem], freq > 0 else { continue }
                matchedUnique += 1
                let docFreq = Double(df[stem] ?? 0)
                let idf = log(1.0 + (docCount - docFreq + 0.5) / (docFreq + 0.5))
                let denom = Double(freq) + k1 * (1.0 - b + b * (Double(doc.tokens.count) / avgDocLen))
                score += idf * (Double(freq) * (k1 + 1.0)) / max(0.001, denom)
            }
            guard matchedUnique >= minMatchedTerms else { continue }

            // Bonus when most/all content terms co-occur in the same passage.
            let coverage = Double(matchedUnique) / Double(max(1, uniqueStems.count))
            score *= (0.7 + 0.65 * coverage)

            if normalizedPhrase.count >= 6, doc.lower.contains(normalizedPhrase) {
                score += 2.2
            }

            if wantsNumber && doc.text.range(of: #"\d"#, options: .regularExpression) != nil {
                score += 0.9
            }

            // Penalize boilerplate one-word headings or massive multi-paragraph walls.
            if doc.text.count < 24 { score *= 0.65 }
            if doc.text.count > 900 { score *= 0.8 }

            if score >= 0.75 {
                let excerpt = bestSentence(in: doc.text, matching: queryTerms)
                matches.append(PointedPassageMatch(index: doc.index, score: score, excerpt: excerpt))
            }
        }

        return matches
            .sorted { a, b in
                if abs(a.score - b.score) > 0.001 { return a.score > b.score }
                return a.index < b.index
            }
            .prefix(limit)
            .map { $0 }
    }

    private static func tokenize(_ raw: String) -> [String] {
        raw.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { $0.count >= 2 && !stopWords.contains($0) }
    }

    private static func lightStem(_ word: String) -> String {
        guard word.count > 4 else { return word }
        for suffix in ["ing", "ied", "ies", "ed", "es", "ly", "s"] {
            if word.hasSuffix(suffix) && word.count - suffix.count >= 3 {
                if suffix == "ies" || suffix == "ied" {
                    return String(word.dropLast(3)) + "y"
                }
                return String(word.dropLast(suffix.count))
            }
        }
        return word
    }

    private static func bestSentence(in text: String, matching terms: [String]) -> String {
        let sentences = text
            .replacingOccurrences(of: "\n", with: " ")
            .components(separatedBy: CharacterSet(charactersIn: ".!?"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 12 }
        guard !sentences.isEmpty else {
            return String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(140))
        }
        let stems = Set(terms.map(lightStem))
        let best = sentences.max { a, b in
            let sa = tokenize(a).filter { stems.contains(lightStem($0)) }.count
            let sb = tokenize(b).filter { stems.contains(lightStem($0)) }.count
            return sa < sb
        } ?? sentences[0]
        return String(best.prefix(160))
    }
}

// MARK: - 2. Conservative Commit Classifier & Agent Undo Ledger

public enum ActionSource: String, Codable, Sendable, Equatable {
    case human
    case agent
}

public enum ActionReversibility: Sendable, Equatable {
    case reversible
    case irreversible(reason: String)

    public var requiresCommitGate: Bool {
        if case .irreversible = self { return true }
        return false
    }
}

/// Conservative classifier gating irreversible actions (payments, sends, deletes, merges, posts, form submits).
/// Defaults safely to requiring confirmation for commit-like verbs and mutating forms.
public enum ActionReversibilityClassifier {
    private static let irreversibleNeedles: [(needle: String, reason: String)] = [
        ("place order", "Places an order"),
        ("place your order", "Places an order"),
        ("confirm and pay", "Charges payment"),
        ("confirm payment", "Confirms a payment"),
        ("complete purchase", "Completes a purchase"),
        ("buy now", "Purchases an item"),
        ("checkout", "Enters payment commit"),
        ("pay now", "Charges payment"),
        ("pay $", "Charges payment"),
        ("pay €", "Charges payment"),
        ("pay £", "Charges payment"),
        ("pay invoice", "Pays an invoice"),
        ("void invoice", "Voids an invoice"),
        ("charge ", "Charges payment"),
        ("refund", "Issues a refund"),
        ("request to book", "Books a reservation"),
        ("book now", "Books a reservation"),
        ("transfer", "Transfers funds or ownership"),
        ("wire ", "Initiates a wire transfer"),
        ("send ", "Sends a message"),
        ("reply all", "Sends a reply to all recipients"),
        ("add comment", "Posts a comment"),
        ("post comment", "Publishes a comment"),
        ("publish", "Publishes publicly"),
        ("approve and merge", "Merges a pull request"),
        ("merge pull request", "Merges a pull request"),
        ("squash and merge", "Merges a pull request"),
        ("rebase and merge", "Merges a pull request"),
        ("close issue", "Closes an issue"),
        ("close pull request", "Closes a pull request"),
        ("delete ", "Deletes data"),
        ("remove permanently", "Permanently deletes data"),
        ("cancel order", "Cancels an order"),
        ("cancel subscription", "Cancels a subscription"),
        ("unsubscribe", "Changes subscription state"),
        ("mark as spam", "Marks as spam"),
        ("block user", "Blocks a user"),
        ("leave channel", "Leaves a channel"),
        ("revoke", "Revokes access or credentials"),
        ("sign out", "Ends the current session"),
        ("log out", "Ends the current session"),
        ("submit", "Submits a form")
    ]

    private static let irreversibleExactWords: Set<String> = [
        "send", "pay", "buy", "post", "merge", "delete", "remove", "discard",
        "approve", "confirm", "accept", "comment", "reply", "archive", "report", "block", "refund", "submit"
    ]

    private static let safeReadOnlyVerbs: Set<String> = [
        "search", "filter", "sort", "find", "preview", "expand", "collapse",
        "show more", "next", "previous", "load more", "download", "export", "copy", "print"
    ]

    public static func classify(
        actionLabel: String,
        httpMethod: String? = nil,
        isFormSubmit: Bool = false
    ) -> ActionReversibility {
        let lower = actionLabel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let method = httpMethod?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if method == "DELETE" || method == "PUT" || method == "PATCH" {
            return .irreversible(reason: "Mutating \(method ?? "write") request")
        }

        for entry in irreversibleNeedles where lower.contains(entry.needle) {
            return .irreversible(reason: entry.reason)
        }

        let words = lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        if let first = words.first, irreversibleExactWords.contains(first) {
            return .irreversible(reason: "Irreversible '\(first)' action")
        }
        if irreversibleExactWords.contains(lower) {
            return .irreversible(reason: "Irreversible '\(lower)' action")
        }

        if (isFormSubmit || method == "POST"),
           !safeReadOnlyVerbs.contains(where: { lower.contains($0) }) {
            return .irreversible(reason: "Submits data to the site")
        }

        return .reversible
    }
}

public enum UndoActionKind: Codable, Sendable, Equatable {
    /// Restores a plain input/textarea edited by the agent via its probe ref (never a fake DOM attribute).
    case restoreInputValue(ref: String, previousValue: String)
    /// Goes back ONLY when the tab is still on `navigatedURL`.
    case navigateBack(previousURL: String, navigatedURL: String)
    /// Restores a hidden element AND removes its persisted cosmetic rule.
    case unhideElement(host: String, selector: String)
}

public struct AgentUndoEntry: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let tabID: UUID
    public let source: ActionSource
    public let summary: String
    public let kind: UndoActionKind
    public let timestamp: Date

    public init(
        id: UUID = UUID(),
        tabID: UUID,
        source: ActionSource,
        summary: String,
        kind: UndoActionKind,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.tabID = tabID
        self.source = source
        self.summary = summary
        self.kind = kind
        self.timestamp = timestamp
    }
}

/// Bounded undo timeline for reversible agent & hide actions, with automatic TTL expiry so stale
/// entries from earlier in the session never surprise the user.
public struct AgentUndoLedger: Sendable, Equatable {
    public private(set) var entries: [AgentUndoEntry] = []
    public static let maxEntries = 50
    public static let defaultMaxAge: TimeInterval = 180

    public init(entries: [AgentUndoEntry] = []) {
        self.entries = entries
    }

    public mutating func record(_ entry: AgentUndoEntry) {
        entries.append(entry)
        if entries.count > Self.maxEntries {
            entries.removeFirst(entries.count - Self.maxEntries)
        }
    }

    /// Returns the most recent fresh undo entry (default <= 3 min old) without removing it.
    public func peekLast(
        forTab tabID: UUID? = nil,
        agentOnly: Bool = false,
        now: Date = Date(),
        maxAge: TimeInterval = AgentUndoLedger.defaultMaxAge
    ) -> AgentUndoEntry? {
        entries.reversed().first { entry in
            if let tabID, entry.tabID != tabID { return false }
            if agentOnly && entry.source != .agent { return false }
            if maxAge > 0, now.timeIntervalSince(entry.timestamp) > maxAge { return false }
            return true
        }
    }

    /// Removes a specific entry by ID (call AFTER undo succeeds so failed undos aren't silently lost).
    @discardableResult
    public mutating func remove(id: UUID) -> AgentUndoEntry? {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return nil }
        return entries.remove(at: idx)
    }

    /// Pops and returns the most recent fresh undo entry.
    public mutating func popLast(
        forTab tabID: UUID? = nil,
        agentOnly: Bool = false,
        now: Date = Date(),
        maxAge: TimeInterval = AgentUndoLedger.defaultMaxAge
    ) -> AgentUndoEntry? {
        guard let target = peekLast(forTab: tabID, agentOnly: agentOnly, now: now, maxAge: maxAge) else { return nil }
        return remove(id: target.id)
    }

    /// Invalidates tab-scoped DOM & navigation entries when the user navigates to a new URL,
    /// keeping `.unhideElement` (which reverses a persisted host rule) intact.
    public mutating func invalidateEntriesOnNavigation(forTab tabID: UUID, preserveNavigatedURL: String? = nil) {
        entries.removeAll { entry in
            guard entry.tabID == tabID else { return false }
            switch entry.kind {
            case .restoreInputValue:
                return true
            case .navigateBack(_, let navigatedURL):
                if let preserveNavigatedURL, preserveNavigatedURL == navigatedURL {
                    return false
                }
                return true
            case .unhideElement:
                return false
            }
        }
    }

    public mutating func clear(forTab tabID: UUID) {
        entries.removeAll { $0.tabID == tabID }
    }
}

// MARK: - 3. Site Verbs (Learned Repeated Host+Path Actions)

public struct LearnedSiteVerb: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let host: String
    public let pathPrefix: String
    public let signature: String
    public var label: String
    public var selectorHint: String
    public var count: Int
    public var lastPerformedAt: Date
    public var isDismissed: Bool

    public init(
        host: String,
        pathPrefix: String = "/",
        signature: String,
        label: String,
        selectorHint: String,
        count: Int = 1,
        lastPerformedAt: Date = Date(),
        isDismissed: Bool = false
    ) {
        self.id = "\(host)|\(pathPrefix)|\(signature)"
        self.host = host
        self.pathPrefix = pathPrefix
        self.signature = signature
        self.label = label
        self.selectorHint = selectorHint
        self.count = count
        self.lastPerformedAt = lastPerformedAt
        self.isDismissed = isDismissed
    }

    private enum CodingKeys: String, CodingKey {
        case id, host, pathPrefix, signature, label, selectorHint, count, lastPerformedAt, isDismissed
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        host = try c.decode(String.self, forKey: .host)
        pathPrefix = try c.decodeIfPresent(String.self, forKey: .pathPrefix) ?? "/"
        signature = try c.decode(String.self, forKey: .signature)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? "\(host)|\(pathPrefix)|\(signature)"
        label = try c.decode(String.self, forKey: .label)
        selectorHint = try c.decode(String.self, forKey: .selectorHint)
        count = try c.decodeIfPresent(Int.self, forKey: .count) ?? 1
        lastPerformedAt = try c.decodeIfPresent(Date.self, forKey: .lastPerformedAt) ?? Date()
        isDismissed = try c.decodeIfPresent(Bool.self, forKey: .isDismissed) ?? false
    }
}

/// Tracks repeated trusted human actions per `(host, pathPrefix)` locally (never values or credentials, never in Private Spaces)
/// and quietly promotes them as `⌘L` site verbs once performed 3+ times.
public struct SiteVerbTracker: Codable, Sendable, Equatable {
    public private(set) var verbsByID: [String: LearnedSiteVerb] = [:]

    public static let promotionThreshold = 3
    public static let maxTrackedVerbs = 120

    private static let forbiddenBareSelectors: Set<String> = [
        "button", "a", "div", "span", "input", "li", "p", "svg"
    ]

    public init(verbsByID: [String: LearnedSiteVerb] = [:]) {
        self.verbsByID = verbsByID
    }

    public mutating func recordAction(
        host rawHost: String,
        path rawPath: String = "/",
        label rawLabel: String,
        selectorHint: String,
        isPrivate: Bool,
        now: Date = Date()
    ) {
        guard !isPrivate else { return }
        let host = Self.normalizeHost(rawHost)
        let pathPrefix = Self.normalizePathPrefix(rawPath)
        let label = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let selector = selectorHint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, label.count >= 2, label.count <= 40, Self.isStrongSelector(selector) else { return }
        // Never learn clearly destructive/commit actions automatically.
        guard !ActionReversibilityClassifier.classify(actionLabel: label).requiresCommitGate else { return }

        let sig = label.lowercased().replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        let id = "\(host)|\(pathPrefix)|\(sig)"
        if var existing = verbsByID[id] {
            existing.count += 1
            existing.lastPerformedAt = now
            existing.selectorHint = selector
            verbsByID[id] = existing
        } else {
            verbsByID[id] = LearnedSiteVerb(
                host: host,
                pathPrefix: pathPrefix,
                signature: sig,
                label: label,
                selectorHint: selector,
                count: 1,
                lastPerformedAt: now
            )
            if verbsByID.count > Self.maxTrackedVerbs {
                let oldest = verbsByID.values.sorted { $0.lastPerformedAt < $1.lastPerformedAt }.first?.id
                if let oldest { verbsByID.removeValue(forKey: oldest) }
            }
        }
    }

    public func promotedVerbs(forHost rawHost: String, path rawPath: String? = nil, limit: Int = 3) -> [LearnedSiteVerb] {
        let host = Self.normalizeHost(rawHost)
        guard !host.isEmpty else { return [] }
        let currentPrefix = rawPath.map(Self.normalizePathPrefix)
        return verbsByID.values
            .filter { verb in
                guard verb.host == host, !verb.isDismissed, verb.count >= Self.promotionThreshold else { return false }
                guard Self.isStrongSelector(verb.selectorHint) else { return false }
                if let currentPrefix, verb.pathPrefix != "/" {
                    return currentPrefix == verb.pathPrefix || currentPrefix.hasPrefix(verb.pathPrefix + "/")
                }
                return true
            }
            .sorted {
                if $0.count != $1.count { return $0.count > $1.count }
                return $0.lastPerformedAt > $1.lastPerformedAt
            }
            .prefix(limit)
            .map { $0 }
    }

    public mutating func dismissVerb(id: String) {
        verbsByID[id]?.isDismissed = true
    }

    public mutating func clearAll() {
        verbsByID.removeAll()
    }

    /// Rejects bare tag selectors (`button`, `a`, `div`) and React dynamic `:r3:` ids that match unrelated elements.
    public static func isStrongSelector(_ selector: String) -> Bool {
        let trimmed = selector.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if forbiddenBareSelectors.contains(trimmed.lowercased()) { return false }
        if trimmed.hasPrefix("#\\:r") || trimmed.hasPrefix("#:r") { return false }
        return trimmed.hasPrefix("#") || trimmed.hasPrefix("[data-testid=") || trimmed.hasPrefix("[aria-label=")
    }

    public static func normalizeHost(_ raw: String) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.hasPrefix("www.") ? String(lower.dropFirst(4)) : lower
    }

    public static func normalizePathPrefix(_ rawPath: String) -> String {
        let parts = rawPath.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        guard let first = parts.first else { return "/" }
        return "/\(first.lowercased())"
    }
}
