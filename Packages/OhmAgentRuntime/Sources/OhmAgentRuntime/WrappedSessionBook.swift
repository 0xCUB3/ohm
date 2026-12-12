import Foundation

/// Which wrapped-agent conversations the in-app Ask panel resumes: Claude `--resume` IDs, Codex threads, one
/// warm ACP agent, and which reply each agent last saw, so a harness the thread moved past never resumes.
/// With `allowReuse` false (Private Spaces, ephemeral windows) nothing is stored or reused.
public struct WrappedSessionBook: Sendable {
    public struct CodexThread: Sendable, Equatable {
        public let id: String
        public let usage: CodexThreadUsage?

        public init(id: String, usage: CodexThreadUsage?) {
            self.id = id
            self.usage = usage
        }
    }

    private var claudeSessionIDs: [String: UUID] = [:]
    /// Claude only creates a session once a turn succeeds, so only those keys may `--resume`.
    private var claudeStarted: Set<String> = []
    private var codexThreads: [String: CodexThread] = [:]
    /// Latest assistant reply ID written by each agent (keyed by `acpKey` or scope key).
    private var lastReplyMessageIDByAgent: [String: UUID] = [:]
    public private(set) var warmACP: (key: String, transport: ACPHarness)?
    /// Bumped by `reset()`. A turn still running when Stop or New Chat reset the book carries the old value, so
    /// its late success or failure can't write into (or evict from) the fresh conversation.
    public private(set) var generation = 0

    public init() {}

    public static func scopeKey(
        spaceID: UUID?,
        harness: HarnessKind,
        permissionMode: HarnessPermissionMode,
        workingDirectory: URL?
    ) -> String {
        "\(spaceID?.uuidString ?? "default")|\(harness.rawValue)|\(permissionMode.rawValue)|\(workingDirectory?.path ?? "")"
    }

    public static func acpKey(executablePath: String, arguments: [String], scopeKey: String) -> String {
        "\(executablePath)|\(arguments.joined(separator: "\u{1F}"))|\(scopeKey)"
    }

    /// Returns the reserved or active Claude session ID for `key` without minting a second UUID, so prewarm
    /// and Turn 1 share the exact same `--session-id` (and Turn 2+ resumes it once Turn 1 succeeds).
    public mutating func peekOrReserveClaudeSession(
        forKey key: String,
        allowReuse: Bool = true
    ) -> (sessionID: UUID, resumeID: String?) {
        guard allowReuse else { return (UUID(), nil) }
        if let existing = claudeSessionIDs[key] {
            return (existing, claudeStarted.contains(key) ? existing.uuidString : nil)
        }
        let fresh = UUID()
        claudeSessionIDs[key] = fresh
        return (fresh, nil)
    }

    /// The session ID for this Claude turn and, when an earlier turn under `key` succeeded, the ID to resume.
    public mutating func claudeTurn(key: String, allowReuse: Bool) -> (sessionID: UUID, resumeID: String?) {
        peekOrReserveClaudeSession(forKey: key, allowReuse: allowReuse)
    }

    public func codexThread(key: String, allowReuse: Bool) -> CodexThread? {
        allowReuse ? codexThreads[key] : nil
    }

    /// The kept ACP agent when it matches `acpKey`; otherwise detaches any agent kept for another key and
    /// returns it as `evicted` for the caller to stop.
    public mutating func takeWarmACP(acpKey: String, allowReuse: Bool) -> (reuse: ACPHarness?, evicted: ACPHarness?) {
        if allowReuse, let warm = warmACP, warm.key == acpKey {
            return (warm.transport, nil)
        }
        let evicted = warmACP?.transport
        warmACP = nil
        return (nil, evicted)
    }

    public mutating func keepWarmACP(_ transport: ACPHarness, acpKey: String, allowReuse: Bool) {
        if allowReuse { warmACP = (acpKey, transport) }
    }

    public mutating func recordSuccess(
        key: String,
        harness: HarnessKind,
        codexThread: CodexThread?,
        allowReuse: Bool,
        generation turnGeneration: Int,
        agentKey: String? = nil,
        replyID: UUID? = nil
    ) {
        guard allowReuse, turnGeneration == generation else { return }
        if harness == .claudeCode { claudeStarted.insert(key) }
        if let codexThread { codexThreads[key] = codexThread }
        if let replyID {
            lastReplyMessageIDByAgent[agentKey ?? key] = replyID
        }
    }

    /// Forgets `key`'s native conversation when the thread moved past its last reply (another harness,
    /// permission mode, workspace, or a local answer wrote the latest message), so A -> B -> A starts A fresh
    /// with the handoff packet instead of resuming its pre-B session. A prewarm reservation that never
    /// replied is left alone. Returns whether it forgot, and the warm ACP agent to stop.
    @discardableResult
    public mutating func forgetIfStale(
        forKey key: String,
        agentKey: String? = nil,
        latestReplyMessageID: UUID?
    ) -> (forgot: Bool, evicted: ACPHarness?) {
        let watermarkKey = agentKey ?? key
        guard let seen = lastReplyMessageIDByAgent[watermarkKey], seen != latestReplyMessageID else {
            return (false, nil)
        }
        return (true, forget(key: key, acpKey: watermarkKey, generation: generation))
    }

    /// A failed turn forgets only its own thread; other Spaces and harnesses keep resuming. Returns the warm ACP
    /// agent to stop when it belonged to this turn.
    public mutating func forget(key: String, acpKey: String, generation turnGeneration: Int) -> ACPHarness? {
        guard turnGeneration == generation else { return nil }
        claudeSessionIDs.removeValue(forKey: key)
        claudeStarted.remove(key)
        codexThreads.removeValue(forKey: key)
        lastReplyMessageIDByAgent.removeValue(forKey: acpKey)
        lastReplyMessageIDByAgent.removeValue(forKey: key)
        guard let warm = warmACP, warm.key == acpKey else { return nil }
        warmACP = nil
        return warm.transport
    }

    /// Stop, Kill Switch, New Chat and Private Space entry: forgets everything. Returns the warm ACP agent to stop.
    public mutating func reset() -> ACPHarness? {
        generation += 1
        claudeSessionIDs.removeAll()
        claudeStarted.removeAll()
        codexThreads.removeAll()
        lastReplyMessageIDByAgent.removeAll()
        let warm = warmACP?.transport
        warmACP = nil
        return warm
    }
}
