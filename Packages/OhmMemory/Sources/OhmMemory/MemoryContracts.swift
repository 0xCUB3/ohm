import Foundation

// Frozen shared contracts for Ohm Memory v2. Wave M2 (runtime, Ohm integration, native UX) builds against these.

// MARK: - Owner

/// Visibility partition of a block: shared with every ordinary Space, or owned by exactly one Space.
/// Lexical statistics and route lookups never cross owners the turn cannot see.
public struct MemoryOwner: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static let shared = MemoryOwner(rawValue: "shared")

    public static func space(_ id: String) -> MemoryOwner {
        MemoryOwner(rawValue: "space:\(id)")
    }

    public var spaceID: String? {
        rawValue.hasPrefix("space:") ? String(rawValue.dropFirst(6)) : nil
    }

    public var description: String { rawValue }
}

// MARK: - Block metadata

/// YAML frontmatter of a v2 single-block Markdown note. `source` records origin only; authority to publish
/// comes from the digest-bound approval ledger, so editing `source` in a text editor grants nothing.
public struct MemoryBlockMetadata: Sendable, Equatable, Hashable, Codable {
    public enum Kind: String, Sendable, Codable, CaseIterable {
        case playbook, preference, convention, rule, fact, episode, note
    }

    public enum Scope: Sendable, Equatable, Hashable, Codable {
        case global
        case space(id: String)
        case project(slug: String, path: String?)
        case site(origin: String?, host: String?)
        case routine(id: String)
        case pack(id: String)

        public var isProject: Bool {
            if case .project = self { true } else { false }
        }

        /// Short human label shown on delivery receipts.
        public var label: String {
            switch self {
            case .global: "Global"
            case .space: "This Space"
            case .project(let slug, _): "Project \(slug)"
            case .site(let origin, let host): "Site \(host ?? origin ?? "")"
            case .routine(let id): "Routine \(id)"
            case .pack(let id): "Pack \(id)"
            }
        }
    }

    public enum Source: String, Sendable, Codable, CaseIterable {
        case user
        case agentConfirmed = "agent-confirmed"
        case observed
        case imported
    }

    public var id: String
    public var kind: Kind
    public var scope: Scope
    public var confidence: Double
    public var source: Source
    public var sourceRef: String?
    public var pin: Bool
    public var ttlDays: Int?
    public var tags: [String]
    public var updatedAt: Date
    public var hitCount: Int
    public var muted: Bool

    public init(
        id: String,
        kind: Kind,
        scope: Scope,
        confidence: Double = 1,
        source: Source = .user,
        sourceRef: String? = nil,
        pin: Bool = false,
        ttlDays: Int? = nil,
        tags: [String] = [],
        updatedAt: Date = Date(),
        hitCount: Int = 0,
        muted: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.scope = scope
        self.confidence = confidence
        self.source = source
        self.sourceRef = sourceRef
        self.pin = pin
        self.ttlDays = ttlDays
        self.tags = tags
        self.updatedAt = updatedAt
        self.hitCount = hitCount
        self.muted = muted
    }

    /// True when a `ttl` has elapsed since `updatedAt`. Pinned notes never expire.
    public func isExpired(at now: Date) -> Bool {
        guard !pin, let ttlDays else { return false }
        return now.timeIntervalSince(updatedAt) > Double(ttlDays) * 86_400
    }
}

// MARK: - Access context

/// Turn-bound authority captured when Ohm creates an Ask turn.
/// Hard law: `isPrivateSpace == true` yields an empty bundle with zero Memory reads, writes, or SQLite opens.
public struct MemoryAccessContext: Sendable, Equatable, Hashable, Codable {
    public var spaceID: String?
    public var isPrivateSpace: Bool
    public var origin: String?
    public var host: String?
    public var projectSlug: String?
    public var projectPath: String?
    public var routineID: String?
    public var turnID: UUID?

    public init(
        spaceID: String? = nil,
        isPrivateSpace: Bool,
        origin: String? = nil,
        host: String? = nil,
        projectSlug: String? = nil,
        projectPath: String? = nil,
        routineID: String? = nil,
        turnID: UUID? = nil
    ) {
        self.spaceID = spaceID
        self.isPrivateSpace = isPrivateSpace
        self.origin = origin
        self.host = host
        self.projectSlug = projectSlug
        self.projectPath = projectPath
        self.routineID = routineID
        self.turnID = turnID
    }

    /// Owners this turn may read: shared blocks plus its own Space. Empty in a Private Space.
    public var visibleOwners: [MemoryOwner] {
        guard !isPrivateSpace else { return [] }
        guard let spaceID, !spaceID.isEmpty else { return [.shared] }
        return [.shared, .space(spaceID)]
    }

    /// Owner that native writes from this turn land in: the turn's Space, or shared when it has none.
    public var writeOwner: MemoryOwner? {
        guard !isPrivateSpace else { return nil }
        guard let spaceID, !spaceID.isEmpty else { return .shared }
        return .space(spaceID)
    }

    /// The host this turn routes by: `host`, else the host of `origin`.
    public var effectiveHost: String? {
        Self.normalizedHost(host) ?? origin.flatMap { URL(string: $0)?.host }.flatMap(Self.normalizedHost)
    }

    /// `scheme://host[:port]`, lowercased, dropping default ports so `https://a.b:443` equals `https://a.b`.
    public static func normalizedOrigin(_ raw: String?) -> String? {
        guard let raw, let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
            let scheme = url.scheme?.lowercased(), let host = normalizedHost(url.host)
        else { return nil }
        let defaultPort = ["http": 80, "https": 443][scheme]
        if let port = url.port, port != defaultPort {
            return "\(scheme)://\(host):\(port)"
        }
        return "\(scheme)://\(host)"
    }

    public static func normalizedHost(_ raw: String?) -> String? {
        guard var host = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !host.isEmpty else {
            return nil
        }
        while host.hasSuffix(".") { host.removeLast() }
        return host.isEmpty ? nil : host
    }
}

// MARK: - Delivery

/// One block the model received, captured when the bundle is rendered so a later edit can't rewrite history.
public struct MemoryDeliveryReceipt: Sendable, Equatable, Hashable, Codable {
    public enum MatchReason: String, Sendable, Codable, CaseIterable {
        case exactOrigin
        case hostAlias
        case projectBinding
        case routineBinding
        case spaceRule
        case pinned
        case lexicalBM25

        /// Higher is more specific; the router orders candidates by this first.
        public var specificity: Int {
            switch self {
            case .exactOrigin: 6
            case .hostAlias: 5
            case .projectBinding: 4
            case .routineBinding: 3
            case .spaceRule: 2
            case .pinned: 1
            case .lexicalBM25: 0
            }
        }
    }

    public let blockID: String
    public let title: String
    public let filePath: String
    public let scopeLabel: String
    public let matchReason: MatchReason
    public let score: Double
    /// Exact text delivered to the model; it appears verbatim in `MemoryBundle.renderedPrompt`.
    public let excerpt: String
    public let tokenCost: Int

    public init(
        blockID: String,
        title: String,
        filePath: String,
        scopeLabel: String,
        matchReason: MatchReason,
        score: Double,
        excerpt: String,
        tokenCost: Int
    ) {
        self.blockID = blockID
        self.title = title
        self.filePath = filePath
        self.scopeLabel = scopeLabel
        self.matchReason = matchReason
        self.score = score
        self.excerpt = excerpt
        self.tokenCost = tokenCost
    }
}

public struct MemoryBundle: Sendable, Equatable, Codable {
    public let renderedPrompt: String
    public let receipts: [MemoryDeliveryReceipt]
    public let totalTokenCost: Int
    public let assemblyMilliseconds: Double

    public init(
        renderedPrompt: String, receipts: [MemoryDeliveryReceipt], totalTokenCost: Int, assemblyMilliseconds: Double
    ) {
        self.renderedPrompt = renderedPrompt
        self.receipts = receipts
        self.totalTokenCost = totalTokenCost
        self.assemblyMilliseconds = assemblyMilliseconds
    }

    public static let empty = MemoryBundle(renderedPrompt: "", receipts: [], totalTokenCost: 0, assemblyMilliseconds: 0)

    public var isEmpty: Bool { receipts.isEmpty }
}

// MARK: - Federated recall

/// One fused result from `memory_recall` across Memory, Ohm history, and finalized Ask turns.
public struct RecallHit: Sendable, Equatable, Hashable, Codable, Identifiable {
    public enum Source: String, Sendable, Codable, CaseIterable {
        case memoryBlock
        case browserHistory
        case askTurn
    }

    public let id: String
    public let source: Source
    public let title: String
    public let snippet: String
    public let pathOrURL: String
    public let spaceID: String?
    public let score: Double
    public let updatedAt: Date

    public init(
        id: String,
        source: Source,
        title: String,
        snippet: String,
        pathOrURL: String,
        spaceID: String?,
        score: Double,
        updatedAt: Date
    ) {
        self.id = id
        self.source = source
        self.title = title
        self.snippet = snippet
        self.pathOrURL = pathOrURL
        self.spaceID = spaceID
        self.score = score
        self.updatedAt = updatedAt
    }

    /// Reciprocal rank fusion (`Σ 1/(60 + rank)`) of source-local lists, deduplicated by `id` with a stable tie-break.
    public static func fuse(_ lists: [[RecallHit]], limit: Int = 10) -> [RecallHit] {
        var scores: [String: (hit: RecallHit, score: Double)] = [:]
        for list in lists {
            for (rank, hit) in list.enumerated() {
                let add = 1.0 / Double(60 + rank + 1)
                if let existing = scores[hit.id] {
                    scores[hit.id] = (existing.hit, existing.score + add)
                } else {
                    scores[hit.id] = (hit, add)
                }
            }
        }
        return scores.values
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.hit.id < $1.hit.id }
            .prefix(max(0, limit))
            .map { entry in
                RecallHit(
                    id: entry.hit.id, source: entry.hit.source, title: entry.hit.title, snippet: entry.hit.snippet,
                    pathOrURL: entry.hit.pathOrURL, spaceID: entry.hit.spaceID, score: entry.score,
                    updatedAt: entry.hit.updatedAt
                )
            }
    }
}

// MARK: - Errors

public enum MemoryNoteError: Error, Sendable, Equatable {
    case privateSpace
    case indexUnavailable
    case blockNotFound(String)
    case notVisible(String)
    case invalidNote(String)
    case legacyBlockReadOnly(String)
    case digestMismatch(expected: String, actual: String)
    case refusedContent
    case transactionNotFound(String)
    case undoConflict(String)
}
