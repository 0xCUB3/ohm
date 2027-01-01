import Foundation
import OhmCore

// MARK: - Limits & Errors

public enum AgentDelegationLimits {
    public static let maxDepth = 2
    public static let maxActiveSubagents = 20
    public static let maxWaitMilliseconds = 45_000
    public static let defaultWaitMilliseconds = 45_000
}

public enum AgentDelegationError: LocalizedError, Sendable, Equatable {
    case unavailable
    case depthExceeded(maxDepth: Int)
    case tooManyActive(max: Int)
    case privateOrLocked
    case macNotFoundOrUnreachable(String)
    case providerUnavailable(String)
    case taskNotFound(UUID)
    case threadNotFound(UUID)
    case worktreeFailed(String)
    case invalidTarget(String)

    public var errorDescription: String? {
        switch self {
        case .unavailable:
            "Delegation is unavailable in this session."
        case .depthExceeded(let maxDepth):
            "Maximum delegation depth (\(maxDepth)) reached. Do the work yourself instead of delegating further."
        case .tooManyActive(let max):
            "Maximum active subagents (\(max)) reached. Wait for one to finish before starting another."
        case .privateOrLocked:
            "Cannot delegate or access threads in a Private or locked Space."
        case .macNotFoundOrUnreachable(let mac):
            "Mac '\(mac)' was not found or is offline."
        case .providerUnavailable(let provider):
            "Provider '\(provider)' is not available or ready on the target Mac."
        case .taskNotFound(let id):
            "Delegated task \(id.uuidString) was not found."
        case .threadNotFound(let id):
            "Thread \(id.uuidString) was not found or is inaccessible."
        case .worktreeFailed(let reason):
            "Could not create git worktree: \(reason)"
        case .invalidTarget(let reason):
            reason
        }
    }
}

// MARK: - Types

public struct AgentOrchestrationTarget: Codable, Sendable, Equatable {
    public let provider: String?
    public let model: String?
    public let effort: String?
    /// Optional Mac UUID or display name. Nil targets the Mac the calling chat runs on.
    public let mac: String?
    /// The folder to work in on another Mac. Nil finds the calling chat's repository there.
    public let workspace: String?

    public init(
        provider: String? = nil, model: String? = nil, effort: String? = nil, mac: String? = nil,
        workspace: String? = nil
    ) {
        self.provider = provider
        self.model = model
        self.effort = effort
        self.mac = mac
        self.workspace = workspace
    }
}

public struct AgentOrchestratorEffortInfo: Codable, Sendable, Equatable {
    public let id: String
    public let label: String

    public init(id: String, label: String) {
        self.id = id
        self.label = label
    }
}

public struct AgentOrchestratorModelInfo: Codable, Sendable, Equatable {
    public let id: String
    public let label: String
    public let isDefault: Bool
    public let defaultEffort: String?
    public let efforts: [AgentOrchestratorEffortInfo]

    public init(
        id: String,
        label: String,
        isDefault: Bool,
        defaultEffort: String?,
        efforts: [AgentOrchestratorEffortInfo]
    ) {
        self.id = id
        self.label = label
        self.isDefault = isDefault
        self.defaultEffort = defaultEffort
        self.efforts = efforts
    }
}

public struct AgentOrchestratorProviderInfo: Codable, Sendable, Equatable {
    public let id: String
    public let label: String
    public let isReady: Bool
    public let status: String?
    public let models: [AgentOrchestratorModelInfo]

    public init(
        id: String,
        label: String,
        isReady: Bool,
        status: String? = nil,
        models: [AgentOrchestratorModelInfo]
    ) {
        self.id = id
        self.label = label
        self.isReady = isReady
        self.status = status
        self.models = models
    }
}

public struct AgentOrchestratorMacInfo: Codable, Sendable, Equatable {
    public let deviceID: String?
    public let name: String
    public let isLocal: Bool
    public let isReachable: Bool
    public let providers: [AgentOrchestratorProviderInfo]
    public let load: DeviceHostLoad?

    public init(
        deviceID: String?,
        name: String,
        isLocal: Bool,
        isReachable: Bool,
        providers: [AgentOrchestratorProviderInfo],
        load: DeviceHostLoad? = nil
    ) {
        self.deviceID = deviceID
        self.name = name
        self.isLocal = isLocal
        self.isReachable = isReachable
        self.providers = providers
        self.load = load
    }
}

public struct AgentOrchestratorCapabilities: Codable, Sendable, Equatable {
    public let currentProvider: String?
    public let currentModel: String?
    public let currentEffort: String?
    public let trustDial: String
    public let delegationDepth: Int
    public let maxDelegationDepth: Int
    public let macs: [AgentOrchestratorMacInfo]

    public init(
        currentProvider: String?,
        currentModel: String?,
        currentEffort: String?,
        trustDial: String,
        delegationDepth: Int,
        maxDelegationDepth: Int = AgentDelegationLimits.maxDepth,
        macs: [AgentOrchestratorMacInfo]
    ) {
        self.currentProvider = currentProvider
        self.currentModel = currentModel
        self.currentEffort = currentEffort
        self.trustDial = trustDial
        self.delegationDepth = delegationDepth
        self.maxDelegationDepth = maxDelegationDepth
        self.macs = macs
    }
}

public enum AgentDelegationIsolation: String, Codable, Sendable, Equatable {
    case shared
    case worktree
}

public enum AgentDelegationMode: String, Codable, Sendable, Equatable {
    case async
    case wait
}

public enum AgentThreadSendMode: String, Codable, Sendable, Equatable {
    case auto
    case queue
    case steer
}

public struct AgentDelegateTaskRequest: Codable, Sendable, Equatable {
    private enum CodingKeys: String, CodingKey {
        case task, target, title, role, isolation, mode, timeoutMs, callerTrustDial
    }

    public let task: String
    public let target: AgentOrchestrationTarget?
    public let title: String?
    public let role: String?
    public let isolation: AgentDelegationIsolation
    public let mode: AgentDelegationMode
    public let timeoutMs: Int?
    /// Caller's effective trust dial mode so the child can never exceed it.
    public let callerTrustDial: TrustDialMode

    public init(
        task: String,
        target: AgentOrchestrationTarget? = nil,
        title: String? = nil,
        role: String? = nil,
        isolation: AgentDelegationIsolation = .shared,
        mode: AgentDelegationMode = .async,
        timeoutMs: Int? = nil,
        callerTrustDial: TrustDialMode = .ask
    ) {
        self.task = task
        self.target = target
        self.title = title
        self.role = role
        self.isolation = isolation
        self.mode = mode
        self.timeoutMs = timeoutMs
        self.callerTrustDial = callerTrustDial
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        task = try container.decode(String.self, forKey: .task)
        target = try container.decodeIfPresent(AgentOrchestrationTarget.self, forKey: .target)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        role = try container.decodeIfPresent(String.self, forKey: .role)
        isolation = try container.decodeIfPresent(AgentDelegationIsolation.self, forKey: .isolation) ?? .shared
        mode = try container.decodeIfPresent(AgentDelegationMode.self, forKey: .mode) ?? .async
        timeoutMs = try container.decodeIfPresent(Int.self, forKey: .timeoutMs)
        callerTrustDial = try container.decodeIfPresent(TrustDialMode.self, forKey: .callerTrustDial) ?? .ask
    }
}

public struct AgentDelegatedTaskStatus: Codable, Sendable, Equatable {
    public let taskId: String
    public let childThreadId: String
    public let provider: String?
    public let model: String?
    public let mac: String?
    public let workState: String
    public let status: String
    public let summary: String?
    public let worktreePath: String?
    /// What to do about a task just given that is still under way.
    public var next: String?
    /// What the task has used, with what it gave away in turn.
    public var usage = HarnessUsage()
    /// The tasks an `ohm exec` run gave, when the run itself is asked about.
    public var tasks: [AgentDelegatedTaskStatus]?

    public init(
        taskId: String,
        childThreadId: String,
        provider: String?,
        model: String?,
        mac: String? = nil,
        workState: String,
        status: String,
        summary: String? = nil,
        worktreePath: String? = nil
    ) {
        self.taskId = taskId
        self.childThreadId = childThreadId
        self.provider = provider
        self.model = model
        self.mac = mac
        self.workState = workState
        self.status = status
        self.summary = summary
        self.worktreePath = worktreePath
    }
}

/// What `delegate_task` answers is how the task stands.
public typealias AgentDelegatedTaskResult = AgentDelegatedTaskStatus

public struct AgentDelegatedTaskCancelResult: Codable, Sendable, Equatable {
    public let taskId: String
    public let childThreadId: String
    public let cancelledCount: Int
    public let status: String

    public init(taskId: String, childThreadId: String, cancelledCount: Int, status: String) {
        self.taskId = taskId
        self.childThreadId = childThreadId
        self.cancelledCount = cancelledCount
        self.status = status
    }
}

public struct AgentThreadListRequest: Codable, Sendable, Equatable {
    public let mac: String?
    public let query: String?
    public let includeSubagents: Bool
    public let limit: Int

    public init(mac: String? = nil, query: String? = nil, includeSubagents: Bool = false, limit: Int = 25) {
        self.mac = mac
        self.query = query
        self.includeSubagents = includeSubagents
        self.limit = max(1, min(limit, 100))
    }
}

public struct AgentThreadSummaryInfo: Codable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let mac: String?
    public let folder: String?
    public let provider: String?
    public let model: String?
    public let status: String
    public let parentThreadId: String?
    public let updatedAt: String

    public init(
        id: String,
        title: String,
        mac: String?,
        folder: String?,
        provider: String?,
        model: String?,
        status: String,
        parentThreadId: String?,
        updatedAt: String
    ) {
        self.id = id
        self.title = title
        self.mac = mac
        self.folder = folder
        self.provider = provider
        self.model = model
        self.status = status
        self.parentThreadId = parentThreadId
        self.updatedAt = updatedAt
    }
}

public struct AgentThreadListResult: Codable, Sendable, Equatable {
    public let threads: [AgentThreadSummaryInfo]

    public init(threads: [AgentThreadSummaryInfo]) {
        self.threads = threads
    }
}

public struct AgentThreadTurnInfo: Codable, Sendable, Equatable {
    public let id: String
    public let prompt: String
    public let reply: String
    public let status: String
    public let provider: String?
    public let model: String?

    public init(id: String, prompt: String, reply: String, status: String, provider: String?, model: String?) {
        self.id = id
        self.prompt = prompt
        self.reply = reply
        self.status = status
        self.provider = provider
        self.model = model
    }
}

public struct AgentThreadReadResult: Codable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let mac: String?
    public let folder: String?
    public let provider: String?
    public let model: String?
    public let status: String
    public let parentThreadId: String?
    public let turns: [AgentThreadTurnInfo]

    public init(
        id: String,
        title: String,
        mac: String?,
        folder: String?,
        provider: String?,
        model: String?,
        status: String,
        parentThreadId: String?,
        turns: [AgentThreadTurnInfo]
    ) {
        self.id = id
        self.title = title
        self.mac = mac
        self.folder = folder
        self.provider = provider
        self.model = model
        self.status = status
        self.parentThreadId = parentThreadId
        self.turns = turns
    }
}

public struct AgentThreadLaunchRequest: Codable, Sendable, Equatable {
    public let message: String
    public let title: String?
    public let folder: String?
    public let target: AgentOrchestrationTarget?
    public let isolation: AgentDelegationIsolation
    public let callerTrustDial: TrustDialMode

    public init(
        message: String,
        title: String? = nil,
        folder: String? = nil,
        target: AgentOrchestrationTarget? = nil,
        isolation: AgentDelegationIsolation = .shared,
        callerTrustDial: TrustDialMode = .ask
    ) {
        self.message = message
        self.title = title
        self.folder = folder
        self.target = target
        self.isolation = isolation
        self.callerTrustDial = callerTrustDial
    }
}

public struct AgentThreadLaunchResult: Codable, Sendable, Equatable {
    public let threadId: String
    public let title: String
    public let mac: String?
    public let provider: String?
    public let model: String?
    public let folder: String?
    public let worktreePath: String?
    public let status: String

    public init(
        threadId: String,
        title: String,
        mac: String?,
        provider: String?,
        model: String?,
        folder: String?,
        worktreePath: String? = nil,
        status: String
    ) {
        self.threadId = threadId
        self.title = title
        self.mac = mac
        self.provider = provider
        self.model = model
        self.folder = folder
        self.worktreePath = worktreePath
        self.status = status
    }
}

public struct AgentThreadSendRequest: Codable, Sendable, Equatable {
    public let threadId: UUID
    public let message: String
    public let mode: AgentThreadSendMode

    public init(threadId: UUID, message: String, mode: AgentThreadSendMode = .auto) {
        self.threadId = threadId
        self.message = message
        self.mode = mode
    }
}

public struct AgentThreadSendResult: Codable, Sendable, Equatable {
    public let threadId: String
    public let action: String
    public let status: String

    public init(threadId: String, action: String, status: String) {
        self.threadId = threadId
        self.action = action
        self.status = status
    }
}

// MARK: - Host Protocol

public protocol AgentOrchestrationHost: Sendable {
    @MainActor var canDelegate: Bool { get }
    func capabilities(search: String?) async throws -> AgentOrchestratorCapabilities
    func delegateTask(_ request: AgentDelegateTaskRequest) async throws -> AgentDelegatedTaskStatus
    func taskStatus(taskID: UUID) async throws -> AgentDelegatedTaskStatus
    func taskCancel(taskID: UUID) async throws -> AgentDelegatedTaskCancelResult
    func threadList(_ request: AgentThreadListRequest) async throws -> AgentThreadListResult
    func threadRead(threadID: UUID, maxTurns: Int?) async throws -> AgentThreadReadResult
    func threadLaunch(_ request: AgentThreadLaunchRequest) async throws -> AgentThreadLaunchResult
    func threadSend(_ request: AgentThreadSendRequest) async throws -> AgentThreadSendResult
}

extension AgentOrchestrationHost {
    public var canDelegate: Bool { false }
}

// MARK: - Worktree Helper

/// Creates isolated `git worktree` checkouts under `~/.ohm/worktrees/<taskId>`
/// from the parent repo's `HEAD` (excluding uncommitted edits), reusing `FolderMover`'s hardened `Git` runner.
public enum AgentWorktreeManager {
    public static var defaultRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".ohm/worktrees", isDirectory: true)
    }

    public static func slug(from raw: String?) -> String {
        let source = (raw ?? "task").lowercased()
        var out = ""
        var lastWasDash = false
        for scalar in source.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                out.append(Character(scalar))
                lastWasDash = false
            } else if !lastWasDash && !out.isEmpty {
                out.append("-")
                lastWasDash = true
            }
            if out.count >= 32 { break }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? "task" : out
    }

    public static func canonicalPath(_ path: String) -> String {
        if let resolved = realpath(path, nil) {
            defer { free(resolved) }
            return String(cString: resolved)
        }
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    public static func isInsideOrEqual(_ path: String, root: String) -> Bool {
        path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    /// What a new worktree starts from.
    public enum Base: Sendable {
        /// The commit the folder has checked out, without its uncommitted edits.
        case head
        /// What the repository's origin has on its default branch now.
        case origin
    }

    public static func createWorktree(
        repoPath: String,
        taskID: UUID,
        title: String? = nil,
        from base: Base = .head,
        root: URL = defaultRoot
    ) async throws -> (path: String, branch: String) {
        let canonicalRepo = canonicalPath(repoPath)
        let git = Git(canonicalRepo)
        let topLevel: String
        do {
            topLevel = try await git.runAsync(["rev-parse", "--show-toplevel"])
        } catch {
            throw AgentDelegationError.worktreeFailed("'\(repoPath)' is not inside a git repository.")
        }
        let canonicalTopLevel = canonicalPath(topLevel)
        guard isInsideOrEqual(canonicalTopLevel, root: canonicalRepo) else {
            throw AgentDelegationError.worktreeFailed("Repository root lies outside the authorized workspace.")
        }
        let repoGit = Git(canonicalTopLevel)
        let start = try await commit(for: base, in: repoGit)
        let branch = "ohm/\(slug(from: title))-\(taskID.uuidString.prefix(8).lowercased())"
        let destination = root.appendingPathComponent(taskID.uuidString.lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        do {
            _ = try await repoGit.runAsync(["worktree", "add", "-b", branch, destination.path, start])
        } catch {
            throw AgentDelegationError.worktreeFailed(error.localizedDescription)
        }
        return (destination.path, branch)
    }

    /// The branch the folder is on, or its bare commit where the branch says something else, once the repository the
    /// worktree goes to is known to have it.
    private static func commit(for base: Base, in git: Git) async throws -> String {
        if case .origin = base {
            do {
                _ = try await git.runAsync(["fetch", "--quiet", "--no-recurse-submodules", "origin"])
                if (try? await git.runAsync(["rev-parse", "--verify", "--quiet", "refs/remotes/origin/HEAD"])) == nil {
                    _ = try await git.runAsync(["remote", "set-head", "origin", "--auto"])
                }
                return try await git.runAsync(["rev-parse", "--verify", "refs/remotes/origin/HEAD^{commit}"])
            } catch {
                throw AgentDelegationError.worktreeFailed(
                    "The repository's origin could not be read. \(error.localizedDescription)")
            }
        }
        guard let head = try? await git.runAsync(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"]) else {
            throw AgentDelegationError.worktreeFailed("The repository has no commit to start from.")
        }
        let common = try await git.runAsync(["rev-parse", "--path-format=absolute", "--git-common-dir"])
        guard (try? await Git(common).runAsync(["cat-file", "-e", "\(head)^{commit}"])) != nil else {
            throw AgentDelegationError.worktreeFailed(
                "The repository doesn't have the commit this chat works on. Use isolation \"shared\" instead.")
        }
        guard let branch = try? await git.runAsync(["symbolic-ref", "--quiet", "--short", "HEAD"]),
            (try? await git.runAsync(["rev-parse", "--verify", "--quiet", "refs/heads/\(branch)^{commit}"])) == head
        else { return head }
        return branch
    }

    public static func removeWorktree(at path: String, repoRoot: String, branch: String? = nil) async {
        let canonicalRepo = canonicalPath(repoRoot)
        let repoGit = Git(canonicalRepo)
        if let topLevel = try? await repoGit.runAsync(["rev-parse", "--show-toplevel"]) {
            let canonicalTopLevel = canonicalPath(topLevel)
            if isInsideOrEqual(canonicalTopLevel, root: canonicalRepo) {
                let rootGit = Git(canonicalTopLevel)
                _ = try? await rootGit.runAsync(["worktree", "remove", "--force", path])
                _ = try? await rootGit.runAsync(["worktree", "prune"])
                if let branch, !branch.isEmpty {
                    _ = try? await rootGit.runAsync(["branch", "-D", branch])
                }
            }
        }
        if FileManager.default.fileExists(atPath: path) {
            try? FileManager.default.removeItem(atPath: path)
        }
    }
}
