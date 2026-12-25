import Foundation
import OhmCore
import OhmMemory
import OhmPageProbe
import Synchronization
import UniformTypeIdentifiers

// MARK: - Types

public struct AgentToolCall: Sendable, Codable, Hashable {
    public let id: String
    public let name: String
    public let argumentsJSON: String

    public init(id: String = UUID().uuidString, name: String, argumentsJSON: String = "{}") {
        (self.id, self.name, self.argumentsJSON) = (id, name, argumentsJSON)
    }
}

public struct AgentToolResult: Sendable, Codable, Hashable {
    public let callID: String
    public let toolName: String
    public let isError: Bool
    public let contentJSON: String
    /// The one tab it is about, by title and address.
    public let source: String?

    public init(callID: String, toolName: String, isError: Bool, contentJSON: String, source: String? = nil) {
        (self.callID, self.toolName, self.isError, self.contentJSON, self.source) = (
            callID, toolName, isError, contentJSON, source
        )
    }
}

public struct PrefetchedPageExcerpt: Sendable, Equatable {
    public let title: String
    public let url: String
    public let excerpt: String

    public init(title: String, url: String, excerpt: String) {
        (self.title, self.url, self.excerpt) = (title, url, excerpt)
    }
}

public struct AgentResourceContent: Sendable, Equatable {
    public let uri: String
    public let mimeType: String
    public let text: String

    public init(uri: String, mimeType: String, text: String) {
        (self.uri, self.mimeType, self.text) = (uri, mimeType, text)
    }
}

/// What a tool is called, takes and is. What it says it does is in the Ask pack.
public struct AgentToolDefinition: Sendable, Codable, Hashable {
    public let name: String
    public let inputSchemaJSON: String
    public let isReadOnly: Bool
    public let isDestructive: Bool
    public let isIdempotent: Bool

    public init(
        name: String, inputSchemaJSON: String,
        isReadOnly: Bool = false, isDestructive: Bool = false, isIdempotent: Bool = false
    ) {
        (self.name, self.inputSchemaJSON, self.isReadOnly, self.isDestructive, self.isIdempotent) = (
            name, inputSchemaJSON, isReadOnly, isDestructive, isIdempotent
        )
    }
}

public enum SecretDeliveryMode: String, Sendable, Codable, Hashable {
    case file
}

public struct SecretRequestField: Sendable, Codable, Hashable {
    public let name: String
    public let label: String
    public let placeholder: String?
    public let hint: String?
    public let isOptional: Bool
    public let isMultiline: Bool
    public let isSecret: Bool

    public init(
        name: String, label: String, placeholder: String? = nil, hint: String? = nil,
        isOptional: Bool = false, isMultiline: Bool = false, isSecret: Bool = true
    ) {
        self.name = name
        self.label = label
        self.placeholder = placeholder
        self.hint = hint
        self.isOptional = isOptional
        self.isMultiline = isMultiline
        self.isSecret = isSecret
    }
}

public struct SecretPromptRequest: Sendable, Codable, Hashable {
    public let requestID: UUID
    public let title: String
    public let reason: String
    public let fields: [SecretRequestField]
    public let delivery: SecretDeliveryMode
    public let ttlSeconds: Int
    public let threadTitle: String?
    public let providerName: String?
    public let workspaceName: String?

    public init(
        requestID: UUID = UUID(), title: String, reason: String,
        fields: [SecretRequestField], delivery: SecretDeliveryMode = .file, ttlSeconds: Int = 300,
        threadTitle: String? = nil, providerName: String? = nil, workspaceName: String? = nil
    ) {
        self.requestID = requestID
        self.title = title
        self.reason = reason
        self.fields = fields
        self.delivery = delivery
        self.ttlSeconds = ttlSeconds
        self.threadTitle = threadTitle
        self.providerName = providerName
        self.workspaceName = workspaceName
    }

    public func withAttribution(
        threadTitle: String?, providerName: String?, workspaceName: String?
    ) -> SecretPromptRequest {
        SecretPromptRequest(
            requestID: requestID, title: title, reason: reason, fields: fields, delivery: delivery,
            ttlSeconds: ttlSeconds, threadTitle: threadTitle ?? self.threadTitle,
            providerName: providerName ?? self.providerName, workspaceName: workspaceName ?? self.workspaceName)
    }
}

/// Never conforms to `Codable` or `CustomStringConvertible` so values stay out of logs and transcripts.
public struct SecretPromptResponse: Sendable {
    public static let cancelled = SecretPromptResponse(approved: false, values: [:])
    public let approved: Bool
    public let values: [String: String]

    public init(approved: Bool, values: [String: String]) {
        self.approved = approved
        self.values = values
    }
}

/// Optional extension for hosts supporting thread fork, merge-back, worktree handoff, and reactive wakes.
public protocol AgentThreadLifecycleHost: Sendable {
    func forkThread(sourceThreadID: UUID, title: String?) async throws -> String
    func mergeBackThread(sourceThreadID: UUID, targetThreadID: UUID, summary: String) async throws -> String
    func handoffThreadToWorktree(branch: String) async throws -> String
    func registerBackgroundTask(id: String, source: String, title: String) async
    func completeBackgroundTask(id: String, outcome: String, summary: String, wakePrompt: String?) async
    func unregisterBackgroundTask(id: String) async
    func enqueueWake(source: String, outcome: String, summary: String, taskIDs: [String], prompt: String, mode: String)
        async
    func deliverScheduledWake(taskID: String, title: String, prompt: String, steerIfRunning: Bool) async
}

/// Ephemeral secret file store for `request_secret`. File deliveries write `0600` files inside a
/// private `0700` session directory with atomic rollback, TTL expiry, and guaranteed cleanup.
public actor EphemeralSecretVault {
    private struct FileBatch {
        let paths: [String]
        let expiresAt: ContinuousClock.Instant
    }

    public static let maxFields = 8
    public static let defaultTTLSeconds = 300
    public static let minTTLSeconds = 10
    public static let maxTTLSeconds = 3_600

    // gdp: law private_space_never_allows_secret: isPrivateSpace == true => result == false
    // gdp: law look_mode_never_allows_secret: mode == .look => result == false
    public static func isAllowedDelivery(isPrivateSpace: Bool, mode: TrustDialMode) -> Bool {
        !isPrivateSpace && mode != .look
    }

    public static func clampedTTL(_ raw: Int?) -> Int {
        min(max(raw ?? defaultTTLSeconds, minTTLSeconds), maxTTLSeconds)
    }

    public static func validateFields(_ fields: [SecretRequestField]) throws {
        guard !fields.isEmpty, fields.count <= maxFields else {
            throw AgentDispatchError.invalidArguments("request_secret requires 1 to \(maxFields) fields")
        }
        var seen: Set<String> = []
        for field in fields {
            let valid =
                !field.name.isEmpty && field.name.count <= 64
                && field.name.unicodeScalars.allSatisfy {
                    ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0)
                        || $0 == "_" || $0 == "-"
                }
            guard valid else {
                throw AgentDispatchError.invalidArguments(
                    "Invalid secret field name '\(field.name)': use 1-64 ASCII letters, digits, '_' or '-'.")
            }
            guard seen.insert(field.name).inserted else {
                throw AgentDispatchError.invalidArguments("Duplicate secret field name '\(field.name)'.")
            }
            guard !field.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AgentDispatchError.invalidArguments("Secret field '\(field.name)' requires a non-empty label.")
            }
        }
    }

    private var batches: [FileBatch] = []
    private var expiryTask: Task<Void, Never>?
    private var ownedDir: (url: URL, dev: dev_t, ino: ino_t)?

    public init() {}

    /// Writes each value to a unique `0600` file inside a private `0700` session directory.
    /// Rolls back all created files if any write or permission verification fails.
    // gdp: law secret_file_mode_0600: true
    public func writeFiles(values: [String: String], ttlSeconds: Int = defaultTTLSeconds) throws -> [String: String] {
        sweepExpired()
        let dir = try ensureSessionDirectory()
        var paths: [String: String] = [:]
        var created: [String] = []
        do {
            for (name, value) in values {
                let fileURL = dir.appending(path: "\(name)-\(UUID().uuidString.prefix(8).lowercased())")
                let fd = Darwin.open(fileURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
                guard fd >= 0 else {
                    throw AgentDispatchError.blockedByPolicy("Failed to create secret temp file (\(errno)).")
                }
                created.append(fileURL.path)
                defer { Darwin.close(fd) }
                let bytes = Array(value.utf8)
                var written = 0
                while written < bytes.count {
                    let n = bytes.withUnsafeBytes {
                        Darwin.write(fd, $0.baseAddress!.advanced(by: written), bytes.count - written)
                    }
                    guard n > 0 else {
                        throw AgentDispatchError.blockedByPolicy("Failed to write secret temp file (\(errno)).")
                    }
                    written += n
                }
                var st = stat()
                guard fstat(fd, &st) == 0, (st.st_mode & 0o777) == 0o600, st.st_uid == geteuid() else {
                    throw AgentDispatchError.blockedByPolicy("Secret temp file permissions failed verification.")
                }
                paths[name] = fileURL.path
            }
        } catch {
            for path in created { unlink(path) }
            removeSessionDirectoryIfEmpty()
            throw error
        }
        let expiresAt = ContinuousClock.now + .seconds(Self.clampedTTL(ttlSeconds))
        batches.append(FileBatch(paths: created, expiresAt: expiresAt))
        scheduleExpirySweep()
        return paths
    }

    public func cleanup() {
        expiryTask?.cancel()
        expiryTask = nil
        batches.removeAll()
        removeSessionDirectory()
    }

    private func sweepExpired(now: ContinuousClock.Instant = .now) {
        var remaining: [FileBatch] = []
        for batch in batches {
            if batch.expiresAt <= now {
                for path in batch.paths { unlink(path) }
            } else {
                remaining.append(batch)
            }
        }
        batches = remaining
        if batches.isEmpty { removeSessionDirectory() } else { scheduleExpirySweep() }
    }

    private func scheduleExpirySweep() {
        expiryTask?.cancel()
        expiryTask = nil
        guard let nextExpiry = batches.map(\.expiresAt).min() else { return }
        expiryTask = Task { [weak self] in
            let remaining = max(.zero, ContinuousClock.now.duration(to: nextExpiry))
            try? await Task.sleep(for: remaining)
            guard !Task.isCancelled else { return }
            await self?.sweepExpired()
        }
    }

    private func removeSessionDirectoryIfEmpty() {
        if batches.isEmpty { removeSessionDirectory() }
    }

    private func removeSessionDirectory() {
        guard let owned = ownedDir else { return }
        ownedDir = nil
        if Self.statDirectory(owned.url.path, dev: owned.dev, ino: owned.ino) != nil {
            try? FileManager.default.removeItem(at: owned.url)
        }
    }

    private static func statDirectory(
        _ path: String, dev: dev_t? = nil, ino: ino_t? = nil, requiredMode: mode_t? = nil
    ) -> stat? {
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == geteuid(),
            dev.map({ st.st_dev == $0 }) ?? true, ino.map({ st.st_ino == $0 }) ?? true,
            requiredMode.map({ (st.st_mode & 0o777) == $0 }) ?? true
        else { return nil }
        return st
    }

    private func ensureSessionDirectory() throws -> URL {
        if let owned = ownedDir,
            Self.statDirectory(owned.url.path, dev: owned.dev, ino: owned.ino, requiredMode: 0o700) != nil
        {
            return owned.url
        }
        let dir = FileManager.default.temporaryDirectory.appending(
            path: "ohm-secrets-\(UUID().uuidString.lowercased())", directoryHint: .isDirectory)
        guard mkdir(dir.path, 0o700) == 0 else {
            throw AgentDispatchError.blockedByPolicy("Failed to create private secret directory (\(errno)).")
        }
        chmod(dir.path, 0o700)
        guard let st = Self.statDirectory(dir.path, requiredMode: 0o700) else {
            try? FileManager.default.removeItem(at: dir)
            throw AgentDispatchError.blockedByPolicy("Private secret directory permissions failed verification.")
        }
        ownedDir = (url: dir, dev: st.st_dev, ino: st.st_ino)
        return dir
    }
}

public struct AgentApprovalRequest: Sendable, Equatable, Codable {
    public let requestID: UUID
    public let toolName: String
    public let domain: String
    public let actionSummary: String
    public let reversibility: ReversibilityLevel
    public let tabID: UUID?
    public let ref: String?
    public let detail: String?
    public private(set) var scopeTaint: ScopeTaintGate?
    public private(set) var sourceOrigin: String?
    public let targetOrigin: String?
    /// What the action does, when its tool and reversibility don't say it.
    public let kind: ProposedBrowserAction.Kind?
    public let opensNewSite: Bool
    public let signedInTextSource: String?
    public let needsOwnYes: Bool
    /// Why the person is asked, in one sentence.
    public private(set) var reason: String?
    /// What the person is asked about another Mac app, for `computer`.
    public var computer: ComputerQuestion?
    /// The folder an agent's own tool waits to work in, which one yes covers for the chat.
    public var folder: String?
    /// The Mac app the action works in, for `computer`.
    public var appName: String?
    /// What only the person can complete on the page when `toolName == AgentToolDispatcher.signInTool`.
    public var signInNeed: SignInNeed?

    public init(
        requestID: UUID = UUID(), toolName: String, domain: String, actionSummary: String,
        reversibility: ReversibilityLevel, tabID: UUID? = nil, ref: String? = nil, detail: String? = nil,
        scopeTaint: ScopeTaintGate? = nil, sourceOrigin: String? = nil, targetOrigin: String? = nil,
        kind: ProposedBrowserAction.Kind? = nil, opensNewSite: Bool = false, signedInTextSource: String? = nil,
        needsOwnYes: Bool = false, reason: String? = nil, signInNeed: SignInNeed? = nil
    ) {
        self.requestID = requestID
        self.toolName = toolName
        self.domain = domain
        self.actionSummary = actionSummary
        self.reversibility = reversibility
        self.tabID = tabID
        self.ref = ref
        self.detail = detail
        self.scopeTaint = scopeTaint
        self.sourceOrigin = sourceOrigin
        self.targetOrigin = targetOrigin
        self.kind = kind
        self.opensNewSite = opensNewSite
        self.signedInTextSource = signedInTextSource
        self.needsOwnYes = needsOwnYes
        self.reason = reason
        self.signInNeed = signInNeed
    }

    /// What the person is asked when an agent wants to use `tool`, one of its own: the command it runs, or the file it
    /// changes or reads and what it writes there.
    static func ofOwnTool(_ tool: String, command: String?, path: String?, isReading: Bool, detail: [String])
        -> AgentApprovalRequest
    {
        let name = path.map { ($0 as NSString).lastPathComponent }
        let summary = command.map { "Run command: \($0)" } ?? name.map { isReading ? "Read \($0)" : "Change \($0)" }
        let details = [command, path].compactMap(\.self) + detail
        return AgentApprovalRequest(
            toolName: tool, domain: "",
            actionSummary: ApprovalTextSanitizer.bounded(summary ?? "Use \(tool)", limit: 180),
            reversibility: .irreversible,
            detail: details.isEmpty
                ? nil : ApprovalTextSanitizer.bounded(details.joined(separator: "\n\n"), limit: 16_000),
            kind: .command)
    }

    func withScopeContext(taint: ScopeTaintGate, sourceOrigin: String?, reason: String? = nil)
        -> AgentApprovalRequest
    {
        var request = self
        request.scopeTaint = taint
        request.sourceOrigin = sourceOrigin
        request.reason = reason ?? self.reason
        return request
    }

    public var proposedAction: ProposedBrowserAction {
        let pageWrite = ["browser_act", "browser_batch"].contains(toolName)
        let kind: ProposedBrowserAction.Kind =
            self.kind ?? (reversibility == .irreversible ? .delete : pageWrite ? .submit : .draft)
        let canonicalTarget =
            targetOrigin.flatMap(AgentToolDispatcher.strictCanonicalOrigin(forURLString:))
            ?? AgentToolDispatcher.strictCanonicalOrigin(forURLString: domain)
            ?? domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ProposedBrowserAction(
            kind: kind, origin: canonicalTarget, targetSummary: actionSummary, opensNewSite: opensNewSite,
            signedInTextSource: signedInTextSource, needsOwnYes: needsOwnYes)
    }
}

public struct AgentPolicyContext: Sendable {
    public let isPrivateSpace: Bool
    public let trustDialMode: TrustDialMode
    public let autoStartDriving: Bool
    public let isHumanDirectAction: Bool
    public let computerUseEnabled: Bool
    public let memoryAccess: MemoryAccessContext?
    public let approvalHandler: (@Sendable (AgentApprovalRequest) async -> Bool)?
    public let workspaceApprovalHandler: (@Sendable (WorkspaceApprovalRequest) async -> WorkspaceApprovalDecision)?
    public let onWorkspaceBound: (@Sendable (WorkspaceBindingEvent) async -> Void)?
    /// The person's settings, read again at each action so a change reaches the next one; nil follows
    /// `trustDialMode`.
    public let permissions: (@Sendable () async -> AgentPermissions)?
    /// Told about each payment that went ahead because the person turned that question off.
    public let onUnaskedPayment: (@Sendable (AgentApprovalRequest) async -> Void)?
    /// Hears of each saved sign-in an agent used, for the chat to say.
    public let onVaultUsed: (@Sendable (VaultUse) async -> Void)?
    /// Per-call tool exclusions enforced across direct calls, `tool_search`, and `tool_call`.
    public let excludedToolNames: Set<String>

    public init(
        isPrivateSpace: Bool = false, trustDialMode: TrustDialMode = .ask, autoStartDriving: Bool = true,
        isHumanDirectAction: Bool = false, computerUseEnabled: Bool = false, memoryAccess: MemoryAccessContext? = nil,
        approvalHandler: (@Sendable (AgentApprovalRequest) async -> Bool)? = nil,
        workspaceApprovalHandler: (@Sendable (WorkspaceApprovalRequest) async -> WorkspaceApprovalDecision)? = nil,
        onWorkspaceBound: (@Sendable (WorkspaceBindingEvent) async -> Void)? = nil,
        permissions: (@Sendable () async -> AgentPermissions)? = nil,
        onUnaskedPayment: (@Sendable (AgentApprovalRequest) async -> Void)? = nil,
        onVaultUsed: (@Sendable (VaultUse) async -> Void)? = nil,
        excludedToolNames: Set<String> = []
    ) {
        self.isPrivateSpace = isPrivateSpace
        self.trustDialMode = trustDialMode
        self.autoStartDriving = autoStartDriving
        self.isHumanDirectAction = isHumanDirectAction
        self.computerUseEnabled = computerUseEnabled
        self.memoryAccess = memoryAccess
        self.approvalHandler = approvalHandler
        self.workspaceApprovalHandler = workspaceApprovalHandler
        self.onWorkspaceBound = onWorkspaceBound
        self.permissions = permissions
        self.onUnaskedPayment = onUnaskedPayment
        self.onVaultUsed = onVaultUsed
        self.excludedToolNames = excludedToolNames
    }

    public func withExcludedToolNames(_ excluded: Set<String>) -> AgentPolicyContext {
        guard !excluded.isEmpty else { return self }
        return AgentPolicyContext(
            isPrivateSpace: isPrivateSpace, trustDialMode: trustDialMode, autoStartDriving: autoStartDriving,
            isHumanDirectAction: isHumanDirectAction, computerUseEnabled: computerUseEnabled,
            memoryAccess: memoryAccess, approvalHandler: approvalHandler,
            workspaceApprovalHandler: workspaceApprovalHandler, onWorkspaceBound: onWorkspaceBound,
            permissions: permissions, onUnaskedPayment: onUnaskedPayment, onVaultUsed: onVaultUsed,
            excludedToolNames: excludedToolNames.union(excluded))
    }

    func currentPermissions() async -> AgentPermissions {
        if let permissions { return await permissions() }
        return AgentPermissions(mode: trustDialMode)
    }

    public var effectiveMemoryAccess: MemoryAccessContext {
        if let memoryAccess { return memoryAccess }
        return MemoryAccessContext(spaceID: nil, isPrivateSpace: isPrivateSpace)
    }
}

public enum AgentDispatchError: Error, Sendable, Equatable, CustomStringConvertible, LocalizedError {
    case unknownTool(String)
    case invalidArguments(String)
    case deniedByTrustDial(mode: TrustDialMode, tool: String)
    case privateSpaceMemoryBlocked
    case privateSpaceReadBlocked
    /// The tab was closed, or its Space locked, since the agent learned of it, with the page it last read there.
    case tabClosed(address: String?)
    case tabOutOfScope(tabID: UUID)
    case tabTakenOut
    case blockedByPolicy(String)
    case declinedByPerson(AgentApprovalRequest)
    case humanDriving
    case sessionStopped
    case dispatchGrantInvalidated
    case approvalRequired(AgentApprovalRequest)
    case noTabSelected
    case replUnavailable
    case computerUseBlocked(String)

    public var description: String {
        switch self {
        case .unknownTool(let name): "Unknown tool '\(name)'. Call tools/list to see the available Ohm tools."
        case .invalidArguments(let detail): detail
        case .deniedByTrustDial(let mode, let tool):
            "'\(tool)' is not allowed in \(mode.title) mode, which never changes anything. The person can choose Ask or Full Access in Settings."
        case .privateSpaceMemoryBlocked: "Sovereign Memory is disabled inside Private Spaces."
        case .privateSpaceReadBlocked: "Private Space tabs and data cannot be read or modified by agents."
        case .tabClosed(let address):
            "That tab isn't open any more, or its Space is locked.\(address.map { " It showed \($0)." } ?? "") Open the page again with browser_open, which shares the user's sign-ins."
        case .tabOutOfScope(let tabID):
            "Tab \(tabID.uuidString) is outside this turn's attached tab scope. Attach it or call browser_tabs to pick an attached tab."
        case .tabTakenOut:
            "The user took this page out of the chat. Tell them: “You took this page out of the chat. Attach it to let me read it.”"
        case .blockedByPolicy(let reason): reason
        case .declinedByPerson(let request):
            "The person declined this: \(request.actionSummary). It didn't time out and the page isn't broken, so don't try it again or another way. Go on without it, or say what you need it for."
        case .humanDriving: "Paused because the user is interacting with the tab. Wait for them to resume."
        case .sessionStopped: "This agent session has been stopped. Start a new turn to continue."
        case .dispatchGrantInvalidated:
            "A pending action grant was invalidated by a page change. Capture a fresh snapshot and retry."
        case .approvalRequired(let request):
            "Approval required before running '\(request.toolName)': \(request.actionSummary). \(request.reason ?? "") Nobody can answer that here, so it stays blocked."
        case .noTabSelected: "No active browser tab is selected. Call browser_open or pass a tabID from browser_tabs."
        case .replUnavailable: "The JavaScript REPL is unavailable in this environment."
        case .computerUseBlocked(let detail): detail
        }
    }

    public var errorDescription: String? { description }
}

// MARK: - Lean Tool Catalog

public enum AgentToolCatalog {
    public static let requestSecretToolName = "request_secret"

    private static let intentDescription = "Short user-visible step label; no secrets."

    private static func prop(
        _ type: String, _ desc: String? = nil, default dflt: Any? = nil, min: Int? = nil, max: Int? = nil,
        values: [String]? = nil, items: [String: Any]? = nil, properties: [String: Any]? = nil,
        required: [String] = []
    ) -> [String: Any] {
        var d: [String: Any] = ["type": type]
        if let desc { d["description"] = desc }
        if let dflt { d["default"] = dflt }
        if let min { d["minimum"] = min }
        if let max { d["maximum"] = max }
        if let values { d["enum"] = values }
        if let items { d["items"] = items }
        if let properties { d["properties"] = properties }
        if !required.isEmpty { d["required"] = required }
        return d
    }
    private static func str(_ desc: String? = nil) -> [String: Any] { prop("string", desc) }
    private static func num(_ desc: String? = nil) -> [String: Any] { prop("number", desc) }
    private static func bool(_ dflt: Bool? = nil, _ desc: String? = nil) -> [String: Any] {
        prop("boolean", desc, default: dflt)
    }
    private static func int(
        _ dflt: Int? = nil, min: Int? = nil, max: Int? = nil, _ desc: String? = nil
    ) -> [String: Any] { prop("integer", desc, default: dflt, min: min, max: max) }
    private static func en(_ values: [String], _ dflt: String? = nil, _ desc: String? = nil) -> [String: Any] {
        prop("string", desc, default: dflt, values: values)
    }
    private static func arr(_ items: [String: Any], _ desc: String? = nil) -> [String: Any] {
        prop("array", desc, items: items)
    }
    private static func obj(_ props: [String: Any], required: [String] = [], _ desc: String? = nil) -> [String: Any] {
        prop("object", desc, properties: props, required: required)
    }
    private static func schema(
        _ name: String, _ props: [String: Any] = [:], required: [String] = [], additional: Bool? = nil,
        readOnly: Bool = false, destructive: Bool = false, idempotent: Bool = false
    ) -> AgentToolDefinition {
        var properties = props
        if name.hasPrefix("browser_") { properties["intent"] = str(intentDescription) }
        var root: [String: Any] = ["type": "object", "properties": properties]
        if !required.isEmpty { root["required"] = required }
        if let additional { root["additionalProperties"] = additional }
        return AgentToolDefinition(
            name: name, inputSchemaJSON: OhmJSON.string(root),
            isReadOnly: readOnly, isDestructive: destructive, isIdempotent: idempotent)
    }

    private static var actProps: [String: Any] {
        [
            "ref": str(), "text": str(), "x": num(), "y": num(), "toRef": str(), "toX": num(), "toY": num(),
            "paths": arr(str()), "clearFirst": bool(), "fileName": str(), "contentBase64": str(),
            "action": en([
                "click", "doubleclick", "rightclick", "drag", "fill", "type", "press", "select", "hover", "focus",
                "scroll", "upload", "accept", "dismiss",
            ]),
        ]
    }

    /// Definition for `request_secret`.
    public static let requestSecretTool: AgentToolDefinition = schema(
        requestSecretToolName,
        [
            "title": str("Card heading"),
            "reason": str("Why needed"),
            "fields": arr(
                obj(
                    [
                        "name": str("ASCII id"),
                        "label": str(), "placeholder": str(), "hint": str(),
                        "isOptional": bool(false), "isMultiline": bool(false),
                        "secret": bool(true, "false for non-secret fields like email/username"),
                    ], required: ["name", "label"]), "1-8 fields"),
            "delivery": en(["file"], "file", "0600 temp files"),
            "ttlSeconds": int(
                EphemeralSecretVault.defaultTTLSeconds, min: EphemeralSecretVault.minTTLSeconds,
                max: EphemeralSecretVault.maxTTLSeconds),
        ], required: ["title", "reason", "fields"])

    public static let allTools: [AgentToolDefinition] = [
        schema("browser_tabs", additional: false, readOnly: true, idempotent: true),
        schema(
            "browser_open",
            [
                "url": str(), "urls": arr(str()), "returnSnapshot": bool(true), "returnRead": bool(false),
                "background": bool(true, "false shows tab when user asks"),
            ]),
        schema("browser_close", ["tabID": str()], additional: false, destructive: true),
        schema("browser_focus", ["tabID": str()], required: ["tabID"], additional: false, idempotent: true),
        schema("browser_sign_in", ["tabID": str(), "account": str("Named user/email")], additional: false),
        schema(
            "browser_navigate",
            [
                "tabID": str(), "action": en(["goto", "back", "forward", "reload"], "goto"),
                "url": str(), "engine": en(["compatibility", "default"]),
            ]),
        schema(
            "browser_snapshot",
            [
                "tabID": str(), "interactiveOnly": bool(true), "showHidden": bool(false),
                "selector": str(), "ref": str(), "offset": int(min: 0),
            ], readOnly: true, idempotent: true),
        schema(
            "browser_read",
            [
                "tabID": str(), "tabIDs": arr(str()), "offset": int(min: 0), "maxChars": int(min: 1_000),
                "hidden": bool(false), "fromTop": bool(false),
            ], readOnly: true, idempotent: true),
        schema(
            "browser_transcript",
            ["tabID": str(), "language": str(), "offset": int(min: 0), "maxChars": int(min: 1_000)],
            readOnly: true, idempotent: true),
        schema(
            "browser_copy", ["tabID": str(), "url": str(), "returnSnapshot": bool(true), "returnRead": bool(false)]),
        schema(
            "browser_show", ["tabID": str(), "place": str(), "ref": str(), "to": en(["top", "bottom"])],
            idempotent: true),
        schema(
            "browser_act", actProps.merging(["tabID": str(), "returnSnapshot": bool(true)]) { $1 },
            required: ["action"]),
        schema(
            "browser_batch", ["tabID": str(), "actions": arr(obj(actProps, required: ["action"]))],
            required: ["actions"]),
        schema(
            "browser_menu",
            [
                "do": str("Command name"), "times": int(1), "query": str(), "offset": int(), "limit": int(50),
                "tabID": str(), "list": en(["commands", "downloads", "history", "saved"]),
            ]),
        schema(
            "browser_screenshot",
            [
                "tabID": str(), "annotated": bool(false), "fullPage": bool(false),
                "ref": str("Target element"), "selector": str(), "part": int(1),
                "format": en(["jpeg", "png", "pdf"], "jpeg"),
                "show": bool(false, "Save sharp image; include returned markdown"),
            ], readOnly: true, idempotent: true),
        schema(
            "browser_evaluate",
            ["tabID": str(), "query": str(), "expression": str(), "world": en(["agent", "page"], "agent")]),
        schema("browser_repl", ["code": str()], required: ["code"]),
        schema(
            "browser_fetch",
            [
                "url": str(), "urls": arr(str()), "grep": str(), "offset": int(min: 0), "maxChars": int(),
                "maxLinks": int(),
            ], readOnly: true, idempotent: true),
        schema(
            "browser_search",
            [
                "query": str(), "queries": arr(str()), "limit": int(8), "fetchTop": int(), "grep": str(),
                "maxChars": int(),
            ], readOnly: true, idempotent: true),
        schema(
            "browser_console", ["tabID": str(), "level": str(), "limit": int(50)], readOnly: true, idempotent: true),
        schema(
            "browser_network", ["tabID": str(), "urlContains": str(), "status": int(), "limit": int(50)],
            readOnly: true, idempotent: true),
        schema(
            "browser_spaces",
            [
                "space": str("ID/name; new creates. Omit to list."),
                "name": str("Rename"), "symbol": str("SF Symbol"),
                "color": en(["indigo", "orange", "teal", "rose"]),
                "pages": arr(
                    obj(
                        [
                            "url": str("URL or path"), "as": en(["pinned", "saved", "open"], "pinned"),
                            "folder": str("Target folder"), "title": str(),
                        ], required: ["url"])),
                "chat": obj(["folder": str("Project dir"), "message": str("Initial prompt")]),
                "note": str("Memory note"),
                "sharesSignIns": bool(true, "Share sign-ins/history"),
            ], additional: false, idempotent: true),
        schema(
            "computer",
            [
                "action": en([
                    "apps", "windows", "open", "tree", "click", "type", "key", "scroll",
                    "drag", "set", "select", "menu", "read", "wait", "screenshot", "steps",
                ]), "app": str(), "bundleId": str(), "windowId": int(),
                "ref": str("Ref or exact name"),
                "x": num(), "y": num(), "button": en(["left", "right"]), "count": int(nil, "2=double"),
                "toRef": str(), "toX": num(), "toY": num(), "text": str(), "replace": bool(),
                "key": str("e.g. Enter, Tab, s"),
                "modifiers": arr(en(["command", "shift", "option", "control", "fn"])),
                "direction": en(["up", "down", "left", "right", "top", "bottom"]), "pages": int(),
                "path": arr(str(), "Menu path"), "gone": bool(), "seconds": num(),
                "full": bool(), "picture": bool(), "inPicture": bool(nil, "Use last screenshot px"),
                "region": arr(num(), "x,y,w,h crop"),
                "steps": arr(obj(["action": str()], required: ["action"])),
            ], required: ["action"], destructive: true),
        schema("vault_new_password", ["tabID": str(), "account": str()]),
        schema(
            "memory_recall", ["query": str(), "sources": arr(str()), "limit": int(10)],
            required: ["query"], readOnly: true, idempotent: true),
        schema(
            "memory_search", ["query": str(), "limit": int(10)],
            required: ["query"], readOnly: true, idempotent: true),
        schema("memory_read", ["id": str(), "path": str()], readOnly: true, idempotent: true),
        schema(
            "memory_remember", ["text": str(), "host": str(), "kind": str(), "sourceURL": str()], required: ["text"]),
        schema("memory_forget", ["id": str()], required: ["id"], destructive: true),
        schema(
            "activity_recent", ["limit": int(min: 1, max: 100), "sinceHours": num(), "app": str()],
            readOnly: true, idempotent: true),
        schema(
            "activity_search", ["query": str(), "limit": int(min: 1, max: 100), "sinceHours": num(), "app": str()],
            required: ["query"], readOnly: true, idempotent: true),
        schema("workspace_create", ["name": str()], required: ["name"]),
        schema(
            "workspace_locate",
            [
                "query": str(), "explicitPath": str(), "gitRemote": str(),
                "branch": str(), "filename": str(), "chooseFolderIfMissing": bool(),
            ], readOnly: true, idempotent: true),
        schema(
            "workspace_list", ["path": str(), "candidatePath": str(), "maxEntries": int()],
            readOnly: true, idempotent: true),
        schema(
            "workspace_read", ["path": str(), "candidatePath": str(), "startLine": int(), "endLine": int()],
            required: ["path"], readOnly: true, idempotent: true),
        schema(
            "workspace_write",
            [
                "path": str(), "content": str(), "oldText": str(), "newText": str(),
                "candidatePath": str(), "expectedSha256": str(),
            ], required: ["path"]),
        schema(
            "workspace_run", ["command": str(), "candidatePath": str(), "timeoutSeconds": num()],
            required: ["command"], destructive: true),
        schema("orchestrator_capabilities", ["search": str()], readOnly: true, idempotent: true),
        schema(
            "delegate_task",
            [
                "task": str(), "target": obj(["provider": str(), "model": str(), "effort": str(), "mac": str()]),
                "title": str(), "role": str(), "isolation": en(["shared", "worktree"], "shared"),
                "mode": en(["async", "wait"], "async"), "timeoutMs": int(min: 1_000, max: 45_000),
            ], required: ["task"]),
        schema("task_status", ["taskId": str()], required: ["taskId"], readOnly: true, idempotent: true),
        schema("task_cancel", ["taskId": str()], required: ["taskId"], destructive: true),
        schema(
            "thread_list",
            ["mac": str(), "query": str(), "includeSubagents": bool(false), "limit": int(min: 1, max: 100)],
            readOnly: true, idempotent: true),
        schema(
            "thread_read", ["threadId": str(), "maxTurns": int(min: 1, max: 50)],
            required: ["threadId"], readOnly: true, idempotent: true),
        schema(
            "thread_launch",
            [
                "message": str(), "title": str(), "folder": str(), "mac": str(),
                "provider": str(), "model": str(), "effort": str(), "isolation": en(["shared", "worktree"], "shared"),
            ], required: ["message"]),
        schema(
            "thread_send", ["threadId": str(), "message": str(), "mode": en(["auto", "queue", "steer"], "auto")],
            required: ["threadId", "message"]),
        schema(
            "watch_job",
            [
                "action": en(["watch", "unwatch", "list"]),
                "id": str("Watched job UUID (for unwatch)"),
                "pid": int(min: 1, "Process ID (for watch)"),
                "label": str("Short job label"),
                "logFilePath": str("Optional log file path"),
                "awaited": bool(true, "Hold completion until exit or timeout"),
                "timeoutSeconds": num("Optional timeout in seconds"),
            ], required: ["action"]),
        schema(
            "watch_pull_request",
            [
                "action": en(["watch", "unwatch", "list"]),
                "id": str("PR watch UUID (for unwatch)"),
                "repository": str("owner/repo"),
                "prNumber": int(min: 1, "Pull request number"),
                "until": en(["checksAndReviews", "merged"], "checksAndReviews"),
            ], required: ["action"]),
        schema(
            "thread_fork",
            ["threadID": str("Source thread UUID"), "title": str("Optional title for the forked thread")],
            required: ["threadID"]),
        schema(
            "thread_merge_back",
            [
                "sourceThreadID": str("Source thread UUID"),
                "targetThreadID": str("Target thread UUID"),
                "summary": str("Merge-back summary"),
            ], required: ["sourceThreadID", "targetThreadID", "summary"]),
        schema(
            "worktree_handoff",
            ["branch": str("Branch label for the new git worktree")],
            required: ["branch"]),
        schema(
            "device_list", ["forceRefresh": bool(false), "includePhysical": bool(true)],
            additional: false, readOnly: true, idempotent: true),
        schema(
            "device_open",
            ["deviceId": str("UDID, AVD, serial, or name"), "owner": str("default"), "returnSnapshot": bool(false)],
            required: ["deviceId"]),
        schema(
            "device_snapshot",
            [
                "deviceId": str(), "interactiveOnly": bool(false), "diff": bool(true), "maxDepth": int(min: 6, max: 40),
            ], required: ["deviceId"], readOnly: true, idempotent: true),
        schema(
            "device_act",
            [
                "deviceId": str(),
                "action": en([
                    "tap", "doubleTap", "longPress", "swipe", "type", "fill", "key", "button", "rotate",
                    "openURL", "install", "launch", "terminate", "appearance", "location", "statusBar",
                    "pbcopy", "pbpaste",
                ]),
                "ref": str(), "x": num(), "y": num(), "x2": num(), "y2": num(), "durationMs": int(min: 50, max: 5_000),
                "text": str(), "code": str(), "button": str(), "orientation": str(), "url": str(), "path": str(),
                "bundleId": str(), "arguments": arr(str()), "appearance": en(["light", "dark"]),
                "latitude": num(), "longitude": num(), "time": str(), "batteryLevel": int(min: 0, max: 100),
                "wifiBars": int(min: 0, max: 3), "cellularBars": int(min: 0, max: 4),
            ], required: ["deviceId", "action"]),
        schema(
            "device_logs",
            [
                "deviceId": str(), "lastSeconds": int(30, min: 1, max: 600),
                "maxLines": int(120, min: 1, max: 1_000), "maxChars": int(8_000, min: 128, max: 32_000),
                "filter": str(),
            ], required: ["deviceId"], readOnly: true, idempotent: true),
        schema(
            "device_screenshot",
            [
                "deviceId": str(), "maxWidth": int(1_024, min: 128, max: 2_048),
                "format": en(["jpeg", "png"], "jpeg"), "show": bool(false),
            ], required: ["deviceId"], readOnly: true, idempotent: true),
        schema(
            "device_close", ["deviceId": str(), "owner": str("default"), "shutdown": bool(false)],
            required: ["deviceId"]),
        schema(
            "schedule_task",
            [
                "action": en(["list", "create", "update", "pause", "resume", "delete", "run_now"]),
                "id": str("Task UUID"),
                "title": str(), "prompt": str(), "scheduleType": en(["interval", "fixed_time", "once"]),
                "everySeconds": int(min: 1), "hour": int(min: 0, max: 23), "minute": int(min: 0, max: 59),
                "weekdays": arr(int(min: 1, max: 7)), "runAt": str("ISO-8601"),
                "enabled": bool(), "freshSession": bool(true),
                "sendMode": en(["queue", "auto"], "queue", "queue or auto-steer bound thread"),
                "workspacePath": str(),
            ], required: ["action"]),
        requestSecretTool,
        schema(
            "tool_search",
            ["query": str("Keywords or tool name (* lists all)"), "limit": int(8, min: 1, max: 30)],
            required: ["query"], additional: false, readOnly: true, idempotent: true),
        schema(
            "tool_call",
            [
                "name": str("Exact tool name from tool_search"),
                "arguments": obj([:], "Arguments object for the target tool"),
            ], required: ["name"], additional: false),
    ]

    public static let mcpToolNames: Set<String> = [
        "browser_tabs", "browser_open", "browser_close", "browser_focus", "browser_sign_in",
        "browser_navigate", "browser_snapshot", "browser_read", "browser_transcript", "browser_copy", "browser_show",
        "browser_act", "browser_batch", "browser_menu", "browser_screenshot", "browser_evaluate", "browser_repl",
        "browser_fetch", "browser_search", "browser_console", "browser_network", "browser_spaces", "computer",
        "vault_new_password", "memory_recall", "memory_search", "memory_read", "memory_remember", "memory_forget",
        "activity_recent", "activity_search",
        "device_list", "device_open", "device_snapshot", "device_act", "device_logs", "device_screenshot",
        "device_close", requestSecretToolName, "tool_search", "tool_call",
    ]
    public static let mcpTools: [AgentToolDefinition] = allTools.filter { mcpToolNames.contains($0.name) }
    public static let workspaceToolNames: Set<String> = [
        "workspace_create", "workspace_locate", "workspace_list", "workspace_read", "workspace_write", "workspace_run",
    ]
    public static let workspaceTools: [AgentToolDefinition] = allTools.filter { workspaceToolNames.contains($0.name) }
    public static let orchestrationToolNames: Set<String> = [
        "orchestrator_capabilities", "delegate_task", "task_status", "task_cancel",
        "thread_list", "thread_read", "thread_launch", "thread_send",
        "watch_job", "watch_pull_request", "schedule_task", "thread_fork", "thread_merge_back", "worktree_handoff",
    ]
    public static let askMCPToolNames: Set<String> = mcpToolNames.union(workspaceToolNames)
        .union(orchestrationToolNames)
    public static let askMCPTools: [AgentToolDefinition] = allTools.filter { askMCPToolNames.contains($0.name) }
    /// Hot everyday tools sent eagerly in compact mode; all other tools remain callable and discoverable via `tool_search` + `tool_call`.
    public static let coreToolNames: Set<String> = [
        "browser_tabs", "browser_open", "browser_close", "browser_snapshot", "browser_act", "browser_batch",
        "browser_read", "browser_screenshot", "browser_navigate", "browser_sign_in", "browser_fetch",
        "browser_search", "browser_repl", "delegate_task", "task_status", "thread_read", "tool_search", "tool_call",
    ]
    public static let coreTools: [AgentToolDefinition] = allTools.filter { coreToolNames.contains($0.name) }
    public static let compactTools: [AgentToolDefinition] = coreTools

    public static func compactTools(from tools: [AgentToolDefinition]) -> [AgentToolDefinition] {
        tools.filter { coreToolNames.contains($0.name) }
    }
}

// MARK: - Policy-Enforcing Tool Dispatcher

/// Single policy choke point routing all tool calls from every harness, REPL, and CLI/MCP client.
public actor AgentToolDispatcher {
    // MARK: - Static Variables

    /// How many tabs of one request load side by side; the rest follow as those are done.
    private static let tabsOpenedAtOnce = 8
    private static let scriptEvaluationGate = "browser_evaluate_script"
    private static let computerControlGate = "computer_control"
    private static let spaceSetupGate = "browser_spaces setup"
    /// How much of an outline one answer holds; the rest reads on from `nextOffset`.
    private static let outlineChars = 30_000
    private static let sharedDeviceController = OhmDeviceController()
    private static let jsonEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()
    private static let jsonDecoder = JSONDecoder()

    public typealias SecretPromptHandler = @Sendable (SecretPromptRequest) async -> SecretPromptResponse

    private struct TextRoute: Hashable {
        let source: String
        let target: String
    }

    /// Counts the actions that wait for the person's answer.
    public final class PersonWait: Sendable {
        private let count = Mutex(0)

        public var isWaiting: Bool { count.withLock { $0 > 0 } }

        func begin() { count.withLock { $0 += 1 } }
        func end() { count.withLock { $0 -= 1 } }
    }

    private enum RichToolError: Error {
        case stopped(contentJSON: String)
    }

    // MARK: - Variables

    public let bridge: (any OhmBrowserBridge)?
    public let memoryVault: MemoryVault?
    public let artifactsDirectory: URL
    /// Where the pictures a reply shows are kept, for as long as its chat.
    public let picturesDirectory: URL?
    public let workspaceService: OhmWorkspaceService
    /// What Ohm tells this dispatcher's agent, or nil for the current pack.
    private let ownPack: AskPack?
    public nonisolated var pack: AskPack { ownPack ?? .current }
    public private(set) var allowedToolNames: Set<String>?
    public private(set) var attachedTabID: UUID?
    public private(set) var attachedTabIDs: Set<UUID> = []
    /// The tab a script or the agent said it works in from here on, until the turn ends.
    private var pickedTabID: UUID?
    /// The tab a call last reached, in this turn or an earlier one, and whether it was in this one.
    private var usedTab: (id: UUID, isThisTurn: Bool)?
    /// The tab of the turn's last outline, whose refs the next action names.
    private var outlinedTabID: UUID?
    /// The copies this dispatcher opened that no window shows.
    public private(set) var hiddenCopyIDs: Set<UUID> = []
    /// Which turn's work a copy still loading belongs to.
    private var copyGeneration = 0
    public private(set) var drivingSessionGeneration: UInt64 = 0
    public var replEvaluator: (@Sendable (String, AgentPolicyContext) async throws -> String)?
    public var orchestrationHost: (any AgentOrchestrationHost)?
    public var secretPromptHandler: SecretPromptHandler?
    public let secretVault: EphemeralSecretVault
    private var ownedDeviceController: OhmDeviceController?
    private var ownedScheduledTaskStore: OhmScheduledTaskStore?
    private var scheduledTaskStoreProvider: (@Sendable () async -> OhmScheduledTaskStore?)?
    private var watcherThreadID: UUID?
    private var processWatcherProvider: (@Sendable () async -> OhmProcessWatcher?)?
    private var pullRequestWatcherProvider: (@Sendable () async -> OhmPullRequestWatcher?)?
    private var onWatchedJobRegistered: (@Sendable (OhmWatchedJob) async -> Void)?
    private var onWatchedJobUnwatched: (@Sendable (UUID) async -> Void)?
    private var onDeviceOpened: (@Sendable (String) async -> Void)?
    public private(set) var drivingSession = DrivingSession()
    public private(set) var scopeTaintGate = ScopeTaintGate()
    public private(set) var dispatchGrantGate = DispatchGrantGate()
    /// Whether an action here waits for the person, which no deadline ends.
    public nonisolated let personWait = PersonWait()

    private var inScopeOrigins: Set<String> = []
    /// Origins the person allowed in this turn, and the sites whose signed-in text they let go to each.
    private var approvedOrigins: Set<String> = []
    private var approvedTextRoutes: Set<TextRoute> = []
    /// Hosts the person named in their own messages, never ones a page named.
    private var namedHosts: Set<String> = []
    /// What the person last asked for, or nil for an agent whose person Ohm doesn't hear, such as a command line one.
    private var personRequest: String?
    /// The person's own tabs they attached, asked for or allowed in this turn. An agent's own tabs aren't listed:
    /// the browser says which those are, since the person can take one over at any time.
    private var grantedTabIDs: Set<UUID> = []
    private var signedInText = SignedInTextLedger()
    /// The sites the turn found the person signed in to, in the order it did.
    private var credentialedOrigins: [String] = []
    /// What else private it read last, such as a file, by name.
    private var privateRead: String?
    /// Whether the turn wrote files or ran commands, after which a file's links may be the agent's own.
    private var hasWrittenFiles = false
    private var lastReadOrigin: String?
    /// The page each tab showed when the agent last came to it, for one that is closed by its next look.
    private var readAddresses: [UUID: String] = [:]
    private var latestRefsByTabID: [UUID: [PageRef]] = [:]
    private var latestGenerationByTabID: [UUID: Int] = [:]
    private var latestTreeByTabID: [UUID: String] = [:]
    private var computerUse = ComputerUseSession()
    private var computerTrees = ComputerTreeMemory()
    private var onComputerStopped: (@Sendable () async -> Void)?

    // MARK: - Initializers

    public init(
        bridge: (any OhmBrowserBridge)? = nil, memoryVault: MemoryVault? = nil,
        artifactsDirectory: URL = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ohm-artifacts", isDirectory: true),
        picturesDirectory: URL? = nil, workspaceService: OhmWorkspaceService? = nil,
        allowedToolNames: Set<String>? = nil, pack: AskPack? = nil, secretVault: EphemeralSecretVault? = nil,
        deviceController: OhmDeviceController? = nil, scheduledTaskStore: OhmScheduledTaskStore? = nil
    ) {
        self.bridge = bridge
        self.memoryVault = memoryVault
        self.artifactsDirectory = artifactsDirectory
        self.picturesDirectory = picturesDirectory
        self.workspaceService = workspaceService ?? OhmWorkspaceService()
        self.allowedToolNames = allowedToolNames
        self.ownPack = pack
        self.secretVault = secretVault ?? EphemeralSecretVault()
        self.ownedDeviceController = deviceController
        self.ownedScheduledTaskStore = scheduledTaskStore
    }

    public func setDeviceController(_ controller: OhmDeviceController?) { ownedDeviceController = controller }
    public func setOnDeviceOpened(_ handler: (@Sendable (String) async -> Void)?) { onDeviceOpened = handler }
    public func setScheduledTaskStore(_ store: OhmScheduledTaskStore?) { ownedScheduledTaskStore = store }
    public func setScheduledTaskStoreProvider(_ provider: (@Sendable () async -> OhmScheduledTaskStore?)?) {
        scheduledTaskStoreProvider = provider
    }

    public func setReactiveWatcherProviders(
        threadID: UUID,
        processWatcher: (@Sendable () async -> OhmProcessWatcher?)?,
        pullRequestWatcher: (@Sendable () async -> OhmPullRequestWatcher?)?,
        onJobRegistered: (@Sendable (OhmWatchedJob) async -> Void)? = nil,
        onJobUnwatched: (@Sendable (UUID) async -> Void)? = nil
    ) {
        watcherThreadID = threadID
        processWatcherProvider = processWatcher
        pullRequestWatcherProvider = pullRequestWatcher
        onWatchedJobRegistered = onJobRegistered
        onWatchedJobUnwatched = onJobUnwatched
    }

    private func resolvedDeviceController() -> OhmDeviceController {
        if let existing = ownedDeviceController { return existing }
        return Self.sharedDeviceController
    }

    private func resolvedScheduledTaskStore() async -> OhmScheduledTaskStore {
        if let existing = ownedScheduledTaskStore { return existing }
        if let provided = await scheduledTaskStoreProvider?() { return provided }
        let created = OhmScheduledTaskStore()
        ownedScheduledTaskStore = created
        return created
    }

    public func restrictTools(to allowed: Set<String>?) {
        if let existing = allowedToolNames, let allowed {
            allowedToolNames = existing.intersection(allowed)
        } else {
            allowedToolNames = allowed
        }
    }

    // MARK: - Actions - Driving & Scope

    public func startDriving(attachedTabs: Int = 1) {
        drivingSession.start(attachedTabs: max(0, attachedTabs))
        drivingSessionGeneration &+= 1
    }

    public func humanTakeover() {
        drivingSession.humanTakeover()
        dispatchGrantGate.revokeByStop()
    }

    public func handBack(attachedTabs: Int = 1) {
        drivingSession.handBack(attachedTabs: max(0, attachedTabs))
        drivingSessionGeneration &+= 1
    }

    /// Ends this chat's use of other apps before its next action, until the person asks for something new.
    public func stopComputerUse() { computerUse.stop() }

    /// `action` ends the task as the person stops its use of an app.
    public func setOnComputerStopped(_ action: @escaping @Sendable () async -> Void) { onComputerStopped = action }

    /// The task is over, so nothing uses an app any more.
    public func endComputerUse() async {
        guard computerUse.isInUse else { return }
        computerUse.end()
        await bridge?.endComputerUse(chatID: computerUse.chatID)
    }

    private func stopComputerTask() async {
        computerUse.stop()
        await onComputerStopped?()
    }

    public func invalidatePendingGrantsOnMutation() {
        dispatchGrantGate.invalidateOnMutation()
    }

    /// Starts a turn. `personWords` is what the person wrote in the chat, without any page's text: the sites it names
    /// are in scope, and its text may go anywhere. Every approval of the last turn ends.
    /// `personRequest` is the last thing they asked, which alone says whether they want to see a tab, and with it the
    /// agent keeps to its own tabs and the ones they let it use.
    public func resetScopeForNewRun(
        isPrivate: Bool = false, personWords: String = "", personRequest: String? = nil, attachedTabs: Set<UUID> = []
    ) {
        self.personRequest = personRequest
        grantedTabIDs = attachedTabs
        inScopeOrigins.removeAll()
        approvedOrigins.removeAll()
        approvedTextRoutes.removeAll()
        namedHosts = Self.hosts(namedIn: personWords)
        signedInText.begin(personWords: personWords)
        credentialedOrigins.removeAll()
        privateRead = nil
        hasWrittenFiles = false
        lastReadOrigin = nil
        computerUse.beginTask()
        computerTrees.beginTask()
        scopeTaintGate = ScopeTaintGate()
        let count = isPrivate ? 0 : (attachedTabIDs.isEmpty ? (attachedTabID == nil ? 0 : 1) : attachedTabIDs.count)
        scopeTaintGate.configure(attachedTabs: count, isPrivate: isPrivate)
    }

    public func setAttachedTabID(_ id: UUID?) {
        attachedTabID = id
        pickedTabID = id
        if let id {
            attachedTabIDs.insert(id)
        } else {
            attachedTabIDs.removeAll()
        }
        invalidatePendingGrantsOnMutation()
    }

    public func setAttachedTabID(_ id: UUID?, ifAuthorized: @Sendable () -> Bool) -> Bool {
        guard ifAuthorized() else { return false }
        setAttachedTabID(id)
        return true
    }

    /// Starts over with tab `id` and any others the person attached beside it. `isShown` says the person asked from
    /// `id`, rather than that the chat began there.
    public func replaceAttachedTab(_ id: UUID?, with others: [UUID] = [], isShown: Bool = true) {
        attachedTabID = id
        pickedTabID = nil
        outlinedTabID = nil
        usedTab = (isShown ? id : usedTab?.id ?? id).map { ($0, false) }
        attachedTabIDs = Set([id].compactMap { $0 } + others)
        inScopeOrigins.removeAll()
        invalidatePendingGrantsOnMutation()
    }

    public func setREPLEvaluator(_ evaluator: (@Sendable (String, AgentPolicyContext) async throws -> String)?) {
        replEvaluator = evaluator
    }

    public func setOrchestrationHost(_ host: (any AgentOrchestrationHost)?) {
        orchestrationHost = host
    }

    public func setSecretPromptHandler(_ handler: SecretPromptHandler?) {
        secretPromptHandler = handler
    }

    public func cleanupSecrets() async {
        await secretVault.cleanup()
    }

    // MARK: - Actions - Dispatch

    /// The tabs one call was let into.
    private final class ReachedTabs: Sendable {
        let ids = Mutex<Set<UUID>>([])
    }

    @TaskLocal private static var reachedTabs: ReachedTabs?

    public func dispatch(
        _ call: AgentToolCall, context: AgentPolicyContext = AgentPolicyContext()
    ) async -> AgentToolResult {
        var effectiveName = call.name
        do {
            if let allowedToolNames, !allowedToolNames.contains(call.name) {
                throw AgentDispatchError.unknownTool(call.name)
            }
            if context.excludedToolNames.contains(call.name) {
                throw AgentDispatchError.unknownTool(call.name)
            }
            var args = try decodeArguments(call.argumentsJSON)
            if call.name == "tool_call" {
                let targetName = try Self.string("name", in: args)
                guard !targetName.isEmpty, targetName != "tool_call" else {
                    throw AgentDispatchError.invalidArguments(
                        "tool_call requires a non-empty target 'name' (not 'tool_call').")
                }
                if let allowedToolNames, !allowedToolNames.contains(targetName) {
                    throw AgentDispatchError.unknownTool(targetName)
                }
                if context.excludedToolNames.contains(targetName) {
                    throw AgentDispatchError.unknownTool(targetName)
                }
                guard AgentToolCatalog.allTools.contains(where: { $0.name == targetName }) else {
                    throw AgentDispatchError.unknownTool(targetName)
                }
                if let rawArgs = args["arguments"] {
                    guard let objectArgs = rawArgs as? [String: Any] else {
                        throw AgentDispatchError.invalidArguments("tool_call 'arguments' must be an object.")
                    }
                    args = objectArgs
                } else {
                    args = [:]
                }
                effectiveName = targetName
            }

            try enforceTrustDial(toolName: effectiveName, mode: await context.currentPermissions().mode)
            await configureScopeTaintGate(context: context)
            try enforcePrivateSpaceReadGate(for: effectiveName, context: context)
            try enforceComputerUseGate(for: effectiveName, context: context)
            try await enforceDrivingSession(for: effectiveName, context: context)

            let reached = ReachedTabs()
            let outcome: Result<String, any Error>
            do {
                outcome = .success(
                    try await Self.$reachedTabs.withValue(reached) {
                        try await executeTool(name: effectiveName, args: args, context: context)
                    })
            } catch {
                outcome = .failure(error)
            }
            // What a call read of a page the person took out meanwhile stays here, a failed one's account included.
            let tabIDs = reached.ids.withLock { $0 }
            for tabID in tabIDs { try await refuseTakenOut(tabID) }
            let source = tabIDs.count == 1 ? await describeSource(tabIDs.first) : nil
            do {
                return AgentToolResult(
                    callID: call.id, toolName: effectiveName, isError: false,
                    contentJSON: Self.naming(source, in: try outcome.get()), source: source)
            } catch let error where !(error is AgentDispatchError || error is RichToolError) {
                let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
                return AgentToolResult(
                    callID: call.id, toolName: effectiveName, isError: true,
                    contentJSON: Self.naming(source, in: OhmJSON.string(["error": message])), source: source)
            }
        } catch RichToolError.stopped(let payload) {
            return AgentToolResult(callID: call.id, toolName: effectiveName, isError: true, contentJSON: payload)
        } catch let error as AgentDispatchError where error == .humanDriving {
            var pausePayload: [String: Any] = [
                "kind": "human_takeover", "error": "humanDriving", "paused": true,
                "attachedTabs": drivingSession.attachedTabCount,
                "nextStep": "Finish the interaction in the tab, then press Resume or focus the tab to resume.",
                "resumeVia": "handBack",
            ]
            if let tabID = attachedTabID {
                pausePayload["tabID"] = tabID.uuidString
                if let bridge {
                    let urlString = await resolveTabURLString(tabID: tabID, bridge: bridge)
                    if !urlString.isEmpty { pausePayload["url"] = urlString }
                }
            }
            return AgentToolResult(
                callID: call.id, toolName: effectiveName, isError: true, contentJSON: OhmJSON.string(pausePayload))
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            return AgentToolResult(
                callID: call.id, toolName: effectiveName, isError: true,
                contentJSON: OhmJSON.string(["error": message]))
        }
    }

    /// The tab `id` by its title, address and ID, so an agent notices when an answer is another page's than it thinks.
    private static func trimmed(_ s: String?) -> String {
        s?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private func visibleTabs(on bridge: any OhmBrowserBridge) async -> [AgentTabSummary] {
        await bridge.listTabs(includePrivate: false).filter { !$0.isPrivate }
    }

    private func describeSource(_ id: UUID?) async -> String? {
        guard let id, let bridge, let tab = await visibleTabs(on: bridge).first(where: { $0.id == id }) else {
            return nil
        }
        return "“\(tab.customTitle ?? tab.title)” \(tab.urlString) [tabID: \(id.uuidString)]"
    }

    /// The JSON object `answer` with the tab it is about first.
    private static func naming(_ source: String?, in answer: String) -> String {
        guard let source, answer.hasPrefix("{"), answer != "{}" else { return answer }
        return "\(OhmJSON.string(["tab": source]).dropLast()),\(answer.dropFirst())"
    }

    private func executeTool(name: String, args: [String: Any], context: AgentPolicyContext) async throws -> String {
        switch name {
        case "browser_tabs":
            return try encodeCodable(await visibleTabs(on: try requireBridge()))

        case "browser_spaces":
            let bridge = try requireBridge()
            guard args.contains(where: { $0.key != "intent" }) else {
                return try encodeCodable(await bridge.listSpaces())
            }
            return try await executeSpaceSetup(args: args, bridge: bridge, context: context)

        case "browser_search":
            return try await executeSearch(args: args, context: context)

        case "browser_fetch":
            return try await executeFetch(args: args, context: context)

        case "browser_open":
            return try await executeOpen(args: args, context: context)

        case "browser_close":
            let (bridge, tabID) = try await tabToUse(from: args, uses: context)
            let ok = await bridge.closeTab(id: tabID)
            if ok { forgetClosedTab(tabID) }
            return OhmJSON.string(["ok": ok, "tabID": tabID.uuidString])

        case "browser_focus":
            let (bridge, tabID) = try await tabToUse(from: args, uses: context)
            let ok = await bridge.focusTab(id: tabID)
            if ok { attachedTabID = tabID }
            return OhmJSON.string(["ok": ok, "tabID": tabID.uuidString])

        case "browser_sign_in":
            guard !context.isPrivateSpace else { throw OhmVaultError.privateSpaceBlocked }
            let (bridge, named) = try await tabToUse(from: args, uses: context)
            let tabID = try await bridge.tabToSignIn(for: named)
            return try await signIn(
                tabID: tabID, account: args["account"] as? String, bridge: bridge, context: context)

        case "browser_navigate":
            let (bridge, tabID) = try await tabToUse(from: args, uses: context)
            let action = ((args["action"] as? String) ?? "goto").lowercased()
            let rawEngine = Self.trimmed(args["engine"] as? String).lowercased()
            if action == "reload", !rawEngine.isEmpty {
                let compatibility: Bool
                switch rawEngine {
                case "compatibility": compatibility = true
                case "default": compatibility = false
                default:
                    throw AgentDispatchError.invalidArguments(
                        "browser_navigate reload engine must be 'compatibility' or 'default'")
                }
                let ok = await bridge.switchEngine(tabID: tabID, compatibility: compatibility)
                invalidatePendingGrantsOnMutation()
                let engineName = compatibility ? "compatibility" : "default"
                if ok, let updated = await visibleTabs(on: bridge).first(where: { $0.id == tabID }) {
                    return OhmJSON.string([
                        "ok": true, "tabID": updated.id.uuidString, "title": updated.title,
                        "url": updated.urlString, "engine": engineName,
                    ])
                }
                return OhmJSON.string(["ok": ok, "tabID": tabID.uuidString, "engine": engineName])
            }
            let targetURL: URL?
            if action == "goto" {
                guard let url = Self.address(args["url"] as? String) else {
                    throw AgentDispatchError.invalidArguments("browser_navigate goto requires a valid 'url'")
                }
                try await authorizeOpening(url, toolName: "browser_navigate", context: context)
                targetURL = url
            } else {
                targetURL = nil
            }
            let result = try await bridge.navigate(tabID: tabID, action: action, url: targetURL)
            invalidatePendingGrantsOnMutation()
            return await sayingSignIn(OhmJSON.object(result) as? [String: Any] ?? [:], tabID: tabID, bridge: bridge)

        case "browser_snapshot":
            let (bridge, tabID) = try await tabToUse(from: args)
            let snap = try await captureAndRecordSnapshot(
                tabID: tabID, interactiveOnly: (args["interactiveOnly"] as? Bool) ?? true,
                showHidden: (args["showHidden"] as? Bool) ?? false, selector: args["selector"] as? String,
                rootRef: args["ref"] as? String, bridge: bridge, context: context)
            return await sayingSignIn(
                part(
                    of: snap, from: max(0, Self.intArg(args["offset"]) ?? 0),
                    includeRefs: (args["includeRefs"] as? Bool) ?? false),
                tabID: tabID, bridge: bridge)

        case "browser_read":
            let bridge = try requireBridge()
            let options = Self.readOptions(args)
            guard let rawIDs = args["tabIDs"] as? [String], !rawIDs.isEmpty else {
                return OhmJSON.string(
                    try await readOnePage(from: args, options: options, bridge: bridge, includeTabID: false))
            }
            var outputs: [[String: Any]] = []
            for rawID in rawIDs {
                guard let parsed = UUID(uuidString: rawID) else {
                    outputs.append(["tabID": rawID, "error": "Invalid tabID"])
                    continue
                }
                do {
                    outputs.append(
                        try await readOnePage(
                            from: ["tabID": parsed.uuidString], options: options, bridge: bridge, includeTabID: true))
                } catch {
                    outputs.append(["tabID": rawID, "error": "\(error)"])
                }
            }
            return OhmJSON.string(["pages": outputs])

        case "browser_transcript":
            return try await executeTranscript(args: args)

        case "browser_copy":
            return try await executeCopy(args: args, context: context)

        case "browser_show":
            return try await executeShow(args: args, context: context)

        case "browser_act":
            return try await executeAct(args: args, context: context)

        case "browser_batch":
            return try await executeBatch(args: args, context: context)

        case "browser_menu":
            return try await executeMenu(args: args, context: context)

        case "browser_screenshot":
            let (bridge, tabID) = try await tabToUse(from: args)
            if (args["format"] as? String)?.lowercased() == "pdf" {
                try enforceTrustDial(toolName: "browser_act", mode: await context.currentPermissions().mode)
                return OhmJSON.string(["ok": true, "path": try await bridge.savePDF(tabID: tabID).path])
            }
            let annotated = (args["annotated"] as? Bool) ?? false
            let requested =
                ((args["format"] as? String)?.lowercased()).flatMap {
                    $0 == "jpg" ? .jpeg : ScreenshotFormat(rawValue: $0)
                } ?? .png
            let isFullPage = (args["fullPage"] as? Bool) ?? false
            let (ref, selector) = (args["ref"] as? String, args["selector"] as? String)
            let shows = (args["show"] as? Bool) ?? false
            let isPart = ref != nil || selector != nil
            let picture =
                shows || isPart
                ? try await bridge.picture(tabID: tabID, fullPage: isFullPage, ref: ref, selector: selector) : nil
            var rawData =
                if let picture { picture.data } else {
                    try await bridge.screenshot(tabID: tabID, annotated: annotated, fullPage: isFullPage)
                }
            var parts = 1
            // One pixel of the picture is one of the page's, so a point in it is where a press goes.
            var side = 1_280
            if isFullPage, !isPart {
                (rawData, parts) = await ScreenshotScaler.part(Self.intArg(args["part"]) ?? 1, of: rawData)
                side = 1_800
            } else if let size = try? await bridge.evaluateReadOnly(tabID: tabID, expression: Self.viewportQuery),
                let longest = (try? Self.jsonDecoder.decode([Int].self, from: Data(size.utf8)))?.max(), longest > 0
            {
                side = longest
            }
            let image = await ScreenshotScaler.encode(rawData, maxDimension: side, format: requested)
            // The refs drawn on it are a new outline's, which the next action names.
            if annotated, picture == nil {
                _ = try? await captureAndRecordSnapshot(tabID: tabID, bridge: bridge, context: context)
            }
            let tabURL = await resolveTabURLString(tabID: tabID, bridge: bridge)
            recordReadOrigin(Self.strictCanonicalOrigin(forURLString: tabURL))
            var output: [String: Any] = [
                "tabID": tabID.uuidString, "byteCount": image.data.count, "parts": parts,
                "mimeType": image.format.mimeType,
                image.format == .jpeg ? "base64JPEG" : "base64PNG": image.data.base64EncodedString(),
            ]
            if shows, let picture {
                let folder = picturesDirectory ?? artifactsDirectory.appending(path: "pictures")
                let saved = try await Task.detached { try picture.saveFile(in: folder) }.value
                output["path"] = saved.path
                output["markdown"] = saved.markdown
                output["parts"] = nil
                output["note"] =
                    "The user sees nothing yet. They see this picture, all of it, once your reply has the line in `markdown` as it is. Its passwords and card numbers are covered already."
            }
            return OhmJSON.string(output)

        case "browser_evaluate":
            let bridge = try requireBridge()
            let isPreset = args["query"] != nil
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge, uses: isPreset ? nil : context)
            let rawQuery = ((args["query"] as? String) ?? (args["expression"] as? String))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let presetName = rawQuery?.lowercased()
            let tabURL = await resolveTabURLString(tabID: tabID, bridge: bridge)
            let output: String
            var payload: [String: Any] = ["tabID": tabID.uuidString]
            if let presetName, let safeJS = Self.safeEvaluateExpression(for: presetName) {
                output = try await bridge.evaluateReadOnly(tabID: tabID, expression: safeJS)
                payload["query"] = presetName
            } else {
                guard args["query"] == nil, let expression = rawQuery, !expression.isEmpty else {
                    throw AgentDispatchError.invalidArguments(
                        "browser_evaluate needs `expression` or a `query` preset: title, url, selection, headings, status_text, visible_text, links_count"
                    )
                }
                let world = ((args["world"] as? String) ?? "agent").lowercased()
                guard world == "agent" || world == "page" else {
                    throw AgentDispatchError.invalidArguments("`world` must be agent or page")
                }
                guard let parsedTabURL = URL(string: tabURL),
                    let approvedOrigin = ProbeScript.originString(for: parsedTabURL), approvedOrigin != "null"
                else {
                    throw AgentDispatchError.invalidArguments(
                        "Cannot run custom JavaScript on a page without a verifiable origin.")
                }
                try await authorizeScriptEvaluation(
                    expression, tabID: tabID, tabURL: tabURL, bridge: bridge, context: context)
                try await checkStillAllowed(name, context: context)
                output = try await bridge.evaluateScript(
                    tabID: tabID, expression: expression, inPageWorld: world == "page",
                    expectedOrigin: approvedOrigin.lowercased())
                payload["world"] = world
                invalidatePendingGrantsOnMutation()
            }
            let tabOrigin = Self.strictCanonicalOrigin(forURLString: tabURL)
            recordReadOrigin(tabOrigin)
            let safeOutput = SecretRedactor.redact(output)
            recordText(safeOutput, url: tabURL, isSignedIn: SignedInSigns.areShown(in: output), links: [])
            payload["result"] = safeOutput
            return OhmJSON.string(payload)

        case "browser_console":
            let (bridge, tabID) = try await tabToUse(from: args)
            let rawLevel = ((args["level"] as? String) ?? "all").lowercased()
            let level = rawLevel == "all" ? nil : AgentConsoleLevel(rawValue: rawLevel == "warning" ? "warn" : rawLevel)
            guard rawLevel == "all" || level != nil else {
                throw AgentDispatchError.invalidArguments("`level` must be all, log, info, warn, error, or debug")
            }
            let limit = Self.listLimit(args["limit"])
            let entries = try await bridge.consoleEntries(
                tabID: tabID, level: level, limit: limit, clear: (args["clear"] as? Bool) ?? false
            )
            .filter { level == nil || $0.level == level }
            .suffix(limit)
            .map { entry in
                AgentConsoleEntry(
                    level: entry.level, message: Self.redactTelemetry(entry.message),
                    source: entry.source.map(Self.redactTelemetry), timestampMs: entry.timestampMs)
            }
            return try await encodeTelemetry(Array(entries), tabID: tabID, bridge: bridge)

        case "browser_network":
            let (bridge, tabID) = try await tabToUse(from: args)
            let statusMin = Self.intArg(args["statusMin"] ?? args["status"])
            let urlContains = (args["urlContains"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let limit = Self.listLimit(args["limit"])
            let entries = try await bridge.networkEntries(
                tabID: tabID, statusMin: statusMin, urlContains: nil, limit: urlContains == nil ? limit : 500,
                clear: (args["clear"] as? Bool) ?? false
            )
            .map { entry in
                AgentNetworkEntry(
                    method: entry.method, url: Self.redactTelemetry(entry.url), status: entry.status,
                    resourceType: entry.resourceType, mimeType: entry.mimeType, durationMs: entry.durationMs,
                    transferSize: entry.transferSize, errorText: entry.errorText.map(Self.redactTelemetry),
                    timestampMs: entry.timestampMs)
            }
            .filter { entry in
                let statusOK = statusMin.map { min in entry.errorText != nil || (entry.status ?? 0) >= min } ?? true
                return statusOK && (urlContains.map { entry.url.localizedCaseInsensitiveContains($0) } ?? true)
            }
            .suffix(limit)
            return try await encodeTelemetry(Array(entries), tabID: tabID, bridge: bridge)

        case "browser_repl":
            guard let replEvaluator else { throw AgentDispatchError.replUnavailable }
            let code = try Self.string("code", in: args)
            return try await replEvaluator(code, context)

        case "computer":
            return try await runComputerAction(args: args, context: context)

        case "memory_recall":
            return try await executeMemoryRecall(args: args, context: context)

        case "memory_search":
            return try await executeMemorySearch(args: args, context: context)

        case "memory_read":
            return try await executeMemoryRead(args: args, context: context)

        case "memory_remember":
            return try await executeMemoryRemember(args: args, context: context)

        case "memory_forget":
            return try await executeMemoryForget(args: args, context: context)

        case "activity_recent":
            return try await executeActivityRecent(args: args, context: context)

        case "activity_search":
            return try await executeActivitySearch(args: args, context: context)

        case "workspace_create":
            let folderName = try Self.string("name", in: args)
            return try encodeCodable(await workspaceService.create(name: folderName, context: context))

        case "workspace_locate":
            return try encodeCodable(
                try await workspaceService.locate(
                    query: args["query"] as? String, explicitPath: args["explicitPath"] as? String,
                    gitRemote: args["gitRemote"] as? String, branch: args["branch"] as? String,
                    filename: args["filename"] as? String,
                    chooseFolderIfMissing: args["chooseFolderIfMissing"] as? Bool ?? false, context: context))

        case "workspace_list":
            return try encodeCodable(
                try await workspaceService.list(
                    path: args["path"] as? String, candidatePath: args["candidatePath"] as? String,
                    maxEntries: Self.intArg(args["maxEntries"])))

        case "workspace_read":
            let path = try Self.string("path", in: args)
            let file = try await workspaceService.read(
                path: path, candidatePath: args["candidatePath"] as? String,
                startLine: Self.intArg(args["startLine"]), endLine: Self.intArg(args["endLine"]))
            // Reading the person's own project leaves every site as open as before. What it says still asks on its way out.
            signedInText.record(
                file.content, fromFile: file.relativePath, links: Self.addresses(in: file.content).map(\.absoluteString)
            )
            if !hasWrittenFiles { namedHosts.formUnion(Self.hosts(namedIn: file.content)) }
            return try encodeCodable(file)

        case "workspace_write":
            let path = try Self.string("path", in: args)
            hasWrittenFiles = true
            return try encodeCodable(
                try await workspaceService.write(
                    path: path, content: args["content"] as? String, oldText: args["oldText"] as? String,
                    newText: args["newText"] as? String, candidatePath: args["candidatePath"] as? String,
                    expectedSha256: args["expectedSha256"] as? String, context: context))

        case "workspace_run":
            let command = try Self.string("command", in: args)
            hasWrittenFiles = true
            return try encodeCodable(
                try await workspaceService.run(
                    command: command, candidatePath: args["candidatePath"] as? String,
                    timeoutSeconds: Self.doubleArg(args["timeoutSeconds"]), context: context))

        case "orchestrator_capabilities":
            return try encodeCodable(
                await requireOrchestrationHost(context: context).capabilities(search: args["search"] as? String))

        case "delegate_task":
            let host = try requireOrchestrationHost(context: context)
            let task = try Self.string("task", in: args)
            let target = (args["target"] as? [String: Any]).map(Self.orchestrationTarget)
            let isolation = (args["isolation"] as? String).flatMap(AgentDelegationIsolation.init(rawValue:)) ?? .shared
            let mode = (args["mode"] as? String).flatMap(AgentDelegationMode.init(rawValue:)) ?? .async
            let request = AgentDelegateTaskRequest(
                task: task, target: target, title: args["title"] as? String, role: args["role"] as? String,
                isolation: isolation, mode: mode, timeoutMs: Self.intArg(args["timeoutMs"]),
                callerTrustDial: await context.currentPermissions().mode)
            return try encodeCodable(try await host.delegateTask(request))

        case "task_status":
            let host = try requireOrchestrationHost(context: context)
            return try encodeCodable(try await host.taskStatus(taskID: try Self.uuidArg("taskId", in: args)))

        case "task_cancel":
            let host = try requireOrchestrationHost(context: context)
            return try encodeCodable(try await host.taskCancel(taskID: try Self.uuidArg("taskId", in: args)))

        case "thread_list":
            let host = try requireOrchestrationHost(context: context)
            let request = AgentThreadListRequest(
                mac: args["mac"] as? String, query: args["query"] as? String,
                includeSubagents: args["includeSubagents"] as? Bool ?? false, limit: Self.intArg(args["limit"]) ?? 25)
            return try encodeCodable(try await host.threadList(request))

        case "thread_read":
            let host = try requireOrchestrationHost(context: context)
            return try encodeCodable(
                try await host.threadRead(
                    threadID: try Self.uuidArg("threadId", in: args), maxTurns: Self.intArg(args["maxTurns"])))

        case "thread_launch":
            let host = try requireOrchestrationHost(context: context)
            let message = try Self.string("message", in: args)
            let isolation = (args["isolation"] as? String).flatMap(AgentDelegationIsolation.init(rawValue:)) ?? .shared
            let request = AgentThreadLaunchRequest(
                message: message, title: args["title"] as? String, folder: args["folder"] as? String,
                target: Self.orchestrationTarget(from: args), isolation: isolation,
                callerTrustDial: await context.currentPermissions().mode)
            return try encodeCodable(try await host.threadLaunch(request))

        case "thread_send":
            let host = try requireOrchestrationHost(context: context)
            let threadID = try Self.uuidArg("threadId", in: args)
            let message = try Self.string("message", in: args)
            let mode = (args["mode"] as? String).flatMap(AgentThreadSendMode.init(rawValue:)) ?? .auto
            return try encodeCodable(
                try await host.threadSend(AgentThreadSendRequest(threadId: threadID, message: message, mode: mode)))

        case "watch_job":
            return try await executeWatchJob(args: args, context: context)

        case "watch_pull_request":
            return try await executeWatchPullRequest(args: args, context: context)

        case "thread_fork":
            let host = try requireThreadLifecycleHost(context: context)
            let sourceID = try Self.uuidArg("threadID", in: args)
            let forkedID = try await host.forkThread(sourceThreadID: sourceID, title: args["title"] as? String)
            return OhmJSON.string(["ok": true, "threadID": forkedID])

        case "thread_merge_back":
            let host = try requireThreadLifecycleHost(context: context)
            let sourceID = try Self.uuidArg("sourceThreadID", in: args)
            let targetID = try Self.uuidArg("targetThreadID", in: args)
            let summary = try Self.string("summary", in: args)
            let mergedID = try await host.mergeBackThread(
                sourceThreadID: sourceID, targetThreadID: targetID, summary: summary)
            return OhmJSON.string(["ok": true, "targetThreadID": mergedID])

        case "worktree_handoff":
            let host = try requireThreadLifecycleHost(context: context)
            let branch = try Self.string("branch", in: args)
            let path = try await host.handoffThreadToWorktree(branch: branch)
            return OhmJSON.string(["ok": true, "worktreePath": path, "branch": branch])

        case AgentToolCatalog.requestSecretToolName:
            return try await executeRequestSecret(args: args, context: context)

        case "device_list", "device_open", "device_snapshot", "device_act", "device_logs", "device_screenshot",
            "device_close":
            return try await executeDeviceTool(name: name, args: args, context: context)

        case "schedule_task":
            return try await executeScheduleTask(args: args, context: context)

        case "tool_search":
            return executeToolSearch(args: args, context: context)

        case "tool_call":
            throw AgentDispatchError.blockedByPolicy("tool_call cannot be invoked recursively.")

        case "vault_new_password":
            guard !context.isPrivateSpace else { throw OhmVaultError.privateSpaceBlocked }
            let (bridge, tabID) = try await tabToUse(from: args, uses: context)
            let url = await resolveTabURLString(tabID: tabID, bridge: bridge)
            let site = URL(string: url)?.host ?? ""
            try await authorize(
                AgentApprovalRequest(
                    toolName: "vault_new_password", domain: site, actionSummary: "Save a new password for \(site)",
                    reversibility: .siteCanUndo, tabID: tabID,
                    targetOrigin: Self.strictCanonicalOrigin(forURLString: url), kind: .fill),
                asksAlways: true, context: context)
            let result = try await bridge.vaultNewPassword(tabID: tabID, account: args["account"] as? String)
            await finishVaultUse(
                .newPassword, site: result.site, account: result.account, tabID: tabID, bridge: bridge,
                context: context)
            return try encodeCodable(result)

        default:
            throw AgentDispatchError.unknownTool(name)
        }
    }

    // MARK: - Private Secrets

    private func requireBridge() throws -> any OhmBrowserBridge {
        guard let bridge else { throw AgentDispatchError.invalidArguments("Browser bridge unavailable") }
        return bridge
    }

    private func requireNonPrivate(_ context: AgentPolicyContext) throws {
        guard !context.isPrivateSpace else { throw AgentDispatchError.privateSpaceReadBlocked }
    }

    private func requireMemoryVault(context: AgentPolicyContext) throws -> (MemoryVault, MemoryAccessContext) {
        let access = context.effectiveMemoryAccess
        guard !access.isPrivateSpace else { throw AgentDispatchError.privateSpaceMemoryBlocked }
        guard let memoryVault else { throw AgentDispatchError.invalidArguments("Memory vault unavailable") }
        return (memoryVault, access)
    }

    private func waitingForPerson<T>(_ body: () async throws -> T) async rethrows -> T {
        personWait.begin()
        defer { personWait.end() }
        return try await body()
    }

    private func requireOrchestrationHost(context: AgentPolicyContext) throws -> any AgentOrchestrationHost {
        guard !context.isPrivateSpace else { throw AgentDelegationError.privateOrLocked }
        guard let orchestrationHost else { throw AgentDelegationError.unavailable }
        return orchestrationHost
    }

    private func requireThreadLifecycleHost(context: AgentPolicyContext) throws -> any AgentThreadLifecycleHost {
        guard !context.isPrivateSpace else { throw AgentDelegationError.privateOrLocked }
        guard let lifecycle = orchestrationHost as? any AgentThreadLifecycleHost else {
            throw AgentDelegationError.unavailable
        }
        return lifecycle
    }

    private func executeWatchJob(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        try requireNonPrivate(context)
        guard let threadID = watcherThreadID, let watcher = await processWatcherProvider?() else {
            throw AgentDelegationError.unavailable
        }
        let action = try Self.string("action", in: args)
        switch action {
        case "list":
            return try encodeCodable(watcher.pendingJobs(forThread: threadID))
        case "watch":
            guard let rawPID = Self.intArg(args["pid"]), rawPID > 0, let pid = pid_t(exactly: rawPID) else {
                throw AgentDispatchError.invalidArguments(
                    "watch_job watch requires a valid positive 32-bit integer 'pid'")
            }
            let validatedLogPath = try await validateWatchedLogPath(args["logFilePath"] as? String)
            let rawLabel = (args["label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = rawLabel?.isEmpty == false ? rawLabel! : "job-\(pid)"
            let awaited = args["awaited"] as? Bool ?? true
            let job = OhmWatchedJob(
                threadID: threadID, pid: pid, label: label, logFilePath: validatedLogPath,
                awaited: awaited, timeoutSeconds: Self.doubleArg(args["timeoutSeconds"]))
            // Register before calling watcher.watch so synchronous already-exited events still match the task ID.
            await onWatchedJobRegistered?(job)
            watcher.watch(job)
            return try encodeCodable(job)
        case "unwatch":
            let id = try Self.uuidArg("id", in: args)
            let removed = watcher.unwatch(id: id)
            if removed { await onWatchedJobUnwatched?(id) }
            return OhmJSON.string(["ok": removed, "id": id.uuidString])
        default:
            throw AgentDispatchError.invalidArguments("Unknown watch_job action '\(action)'")
        }
    }

    private func validateWatchedLogPath(_ raw: String?) async throws -> String? {
        let trimmed = Self.trimmed(raw)
        guard !trimmed.isEmpty else { return nil }
        guard !trimmed.contains("\0") else {
            throw AgentDispatchError.invalidArguments("Invalid watch_job logFilePath.")
        }
        guard let rootURL = await workspaceService.boundWorkspaceURL,
            let canonicalRoot = OhmWorkspaceService.canonicalPath(rootURL.path)
        else {
            throw AgentDispatchError.blockedByPolicy(
                "watch_job logFilePath requires an authorized workspace folder.")
        }
        let expanded = SubprocessLifecycle.expandingTilde(
            trimmed, home: FileManager.default.homeDirectoryForCurrentUser.path)
        let candidate = expanded.hasPrefix("/") ? expanded : canonicalRoot + "/" + expanded
        let fileURL = URL(fileURLWithPath: candidate)
        let leaf = fileURL.lastPathComponent
        guard !leaf.isEmpty, leaf != ".", leaf != ".." else {
            throw AgentDispatchError.invalidArguments("watch_job logFilePath must name a file inside the workspace.")
        }
        let canonicalLog: String? =
            OhmWorkspaceService.canonicalPath(candidate)
            ?? OhmWorkspaceService.canonicalPath(fileURL.deletingLastPathComponent().path).map { $0 + "/" + leaf }
        guard let canonicalLog, OhmWorkspaceService.isInside(canonicalLog, root: canonicalRoot) else {
            throw AgentDispatchError.blockedByPolicy(
                "watch_job logFilePath must be inside the authorized workspace folder.")
        }
        return canonicalLog
    }

    private func executeWatchPullRequest(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        try requireNonPrivate(context)
        guard let threadID = watcherThreadID, let watcher = await pullRequestWatcherProvider?() else {
            throw AgentDelegationError.unavailable
        }
        let action = try Self.string("action", in: args)
        switch action {
        case "list":
            return try encodeCodable(watcher.watches(forThread: threadID))
        case "watch":
            let repo = Self.trimmed(try Self.string("repository", in: args))
            guard !repo.isEmpty, let prNumber = Self.intArg(args["prNumber"]), prNumber > 0 else {
                throw AgentDispatchError.invalidArguments(
                    "watch_pull_request watch requires non-empty 'repository' and positive 'prNumber'")
            }
            let rawUntil = (args["until"] as? String) ?? OhmPRWatchUntil.checksAndReviews.rawValue
            guard let until = OhmPRWatchUntil(rawValue: rawUntil) else {
                throw AgentDispatchError.invalidArguments("until must be 'checksAndReviews' or 'merged'")
            }
            let watch = watcher.watch(threadID: threadID, repository: repo, prNumber: prNumber, until: until)
            return try encodeCodable(watch)
        case "unwatch":
            if let rawID = args["id"] as? String, !rawID.isEmpty {
                let id = try Self.uuidArg("id", in: args)
                let removed = watcher.unwatch(id: id)
                return OhmJSON.string(["ok": removed, "id": id.uuidString])
            }
            let repo = Self.trimmed(try Self.string("repository", in: args))
            guard let prNumber = Self.intArg(args["prNumber"]), prNumber > 0 else {
                throw AgentDispatchError.invalidArguments(
                    "watch_pull_request unwatch requires 'id' or ('repository' and 'prNumber')")
            }
            let match = watcher.watches(forThread: threadID).first {
                $0.repository == repo && $0.prNumber == prNumber
            }
            let removed = match.map { watcher.unwatch(id: $0.id) } ?? false
            return OhmJSON.string(["ok": removed, "repository": repo, "prNumber": prNumber])
        default:
            throw AgentDispatchError.invalidArguments("Unknown watch_pull_request action '\(action)'")
        }
    }

    private static func orchestrationTarget(from dict: [String: Any]) -> AgentOrchestrationTarget {
        AgentOrchestrationTarget(
            provider: dict["provider"] as? String, model: dict["model"] as? String,
            effort: dict["effort"] as? String, mac: dict["mac"] as? String)
    }

    private static func uuidArg(_ name: String, in args: [String: Any]) throws -> UUID {
        guard let id = UUID(uuidString: try string(name, in: args)) else {
            throw AgentDispatchError.invalidArguments("\(name) must be a valid UUID")
        }
        return id
    }

    private func executeRequestSecret(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let mode = await context.currentPermissions().mode
        guard EphemeralSecretVault.isAllowedDelivery(isPrivateSpace: context.isPrivateSpace, mode: mode) else {
            throw context.isPrivateSpace
                ? AgentDispatchError.privateSpaceReadBlocked
                : AgentDispatchError.deniedByTrustDial(mode: mode, tool: AgentToolCatalog.requestSecretToolName)
        }
        let title = Self.trimmed(try Self.string("title", in: args))
        let reason = Self.trimmed(try Self.string("reason", in: args))
        guard !title.isEmpty, !reason.isEmpty else {
            throw AgentDispatchError.invalidArguments("request_secret requires non-empty 'title' and 'reason'")
        }
        guard let rawFields = args["fields"] as? [[String: Any]] else {
            throw AgentDispatchError.invalidArguments("request_secret requires a 'fields' array")
        }
        let fields = try rawFields.map { entry in
            SecretRequestField(
                name: try Self.string("name", in: entry), label: try Self.string("label", in: entry),
                placeholder: entry["placeholder"] as? String, hint: entry["hint"] as? String,
                isOptional: entry["isOptional"] as? Bool ?? false,
                isMultiline: entry["isMultiline"] as? Bool ?? false,
                isSecret: (entry["secret"] as? Bool) ?? (entry["isSecret"] as? Bool) ?? true)
        }
        try EphemeralSecretVault.validateFields(fields)
        let rawDelivery = (args["delivery"] as? String) ?? SecretDeliveryMode.file.rawValue
        guard let delivery = SecretDeliveryMode(rawValue: rawDelivery), delivery == .file else {
            throw AgentDispatchError.invalidArguments("delivery must be 'file'")
        }
        let ttlSeconds = EphemeralSecretVault.clampedTTL(Self.intArg(args["ttlSeconds"]))
        guard let handler = secretPromptHandler else {
            throw AgentDispatchError.blockedByPolicy(
                "Secret requests require an interactive Ohm UI session; no secret prompt handler is attached.")
        }
        let request = SecretPromptRequest(
            title: title, reason: reason, fields: fields, delivery: delivery, ttlSeconds: ttlSeconds)
        let response = await waitingForPerson { await handler(request) }
        guard !Task.isCancelled else { throw AgentDispatchError.sessionStopped }
        let updatedMode = await context.currentPermissions().mode
        guard EphemeralSecretVault.isAllowedDelivery(isPrivateSpace: context.isPrivateSpace, mode: updatedMode) else {
            throw context.isPrivateSpace
                ? AgentDispatchError.privateSpaceReadBlocked
                : AgentDispatchError.deniedByTrustDial(
                    mode: updatedMode, tool: AgentToolCatalog.requestSecretToolName)
        }
        guard response.approved else {
            throw AgentDispatchError.blockedByPolicy("The person cancelled the secret request.")
        }
        var accepted: [String: String] = [:]
        for field in fields {
            let value = response.values[field.name] ?? ""
            guard !value.isEmpty || field.isOptional else {
                throw AgentDispatchError.blockedByPolicy("Required secret field '\(field.name)' was left empty.")
            }
            if !value.isEmpty { accepted[field.name] = value }
        }
        let fieldNames = accepted.keys.sorted()
        let files = try await secretVault.writeFiles(values: accepted, ttlSeconds: ttlSeconds)
        return OhmJSON.string([
            "ok": true, "delivery": delivery.rawValue, "files": files, "fields": fieldNames,
            "ttlSeconds": ttlSeconds,
            "note": "Values were written to 0600 temp files and omitted from chat; cleaned up at turn end or TTL.",
        ])
    }

    // MARK: - Devices & Schedule

    private func executeDeviceTool(name: String, args: [String: Any], context: AgentPolicyContext) async throws
        -> String
    {
        try requireNonPrivate(context)
        let devices = resolvedDeviceController()
        switch name {
        case "device_list":
            let report = await devices.listDevices(
                forceRefresh: args["forceRefresh"] as? Bool ?? false,
                includePhysical: args["includePhysical"] as? Bool ?? true)
            return try encodeCodable(report)
        case "device_open":
            let id = try Self.string("deviceId", in: args)
            let owner = (args["owner"] as? String) ?? "default"
            let opened = try await devices.openDevice(id: id, owner: owner)
            await onDeviceOpened?(opened.device.id)
            var payload = OhmJSON.parseObject(try encodeCodable(opened)) ?? [:]
            if args["returnSnapshot"] as? Bool ?? false {
                let snap = try await devices.snapshot(deviceID: opened.device.id, diffFromPrevious: false)
                payload["snapshot"] = snap.text
            }
            return OhmJSON.string(payload)
        case "device_snapshot":
            let snap = try await devices.snapshot(
                deviceID: try Self.string("deviceId", in: args),
                interactiveOnly: args["interactiveOnly"] as? Bool ?? false,
                diffFromPrevious: args["diff"] as? Bool ?? true,
                maxDepth: Self.intArg(args["maxDepth"]))
            return try encodeCodable(snap)
        case "device_act":
            let id = try Self.string("deviceId", in: args)
            let action = try Self.parseDeviceAction(args)
            return try encodeCodable(try await devices.act(deviceID: id, action: action))
        case "device_logs":
            let entries = try await devices.logs(
                deviceID: try Self.string("deviceId", in: args),
                lastSeconds: Self.intArg(args["lastSeconds"]) ?? 30,
                maxLines: Self.intArg(args["maxLines"]) ?? 120,
                maxChars: Self.intArg(args["maxChars"]) ?? 8_000,
                filter: args["filter"] as? String)
            return try encodeCodable(entries)
        case "device_screenshot":
            let id = try Self.string("deviceId", in: args)
            let format: ScreenshotFormat = (args["format"] as? String)?.lowercased() == "png" ? .png : .jpeg
            let shot = try await devices.screenshot(
                deviceID: id, maxWidth: Self.intArg(args["maxWidth"]) ?? 1_024, format: format)
            var out: [String: Any] = [
                "deviceId": shot.deviceID, "width": shot.width, "height": shot.height,
                "byteCount": shot.data.count, "mimeType": shot.mimeType,
                shot.format == .jpeg ? "base64JPEG" : "base64PNG": shot.data.base64EncodedString(),
            ]
            if args["show"] as? Bool ?? false {
                let folder = picturesDirectory ?? artifactsDirectory.appending(path: "pictures")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let ext = shot.format == .jpeg ? "jpg" : "png"
                let file = folder.appending(path: "device-\(UUID().uuidString.prefix(8)).\(ext)")
                try shot.data.write(to: file, options: .atomic)
                out["path"] = file.path
                out["markdown"] = "![Device screenshot](\(file.absoluteString))"
            }
            return OhmJSON.string(out)
        case "device_close":
            let id = try Self.string("deviceId", in: args)
            let owner = (args["owner"] as? String) ?? "default"
            let shutdown = args["shutdown"] as? Bool ?? false
            await devices.closeDevice(id: id, owner: owner, forceShutdown: shutdown)
            return OhmJSON.string(["ok": true, "deviceId": id, "shutdown": shutdown])
        default:
            throw AgentDispatchError.unknownTool(name)
        }
    }

    private static func parseDeviceAction(_ args: [String: Any]) throws -> OhmDeviceAction {
        let kind = try string("action", in: args)
        let x = doubleArg(args["x"])
        let y = doubleArg(args["y"])
        let ref = args["ref"] as? String
        switch kind {
        case "tap": return .tap(x: x, y: y, ref: ref)
        case "doubleTap": return .doubleTap(x: x, y: y, ref: ref)
        case "longPress": return .longPress(x: x, y: y, ref: ref, durationMs: intArg(args["durationMs"]) ?? 800)
        case "swipe":
            guard let x, let y, let x2 = doubleArg(args["x2"]), let y2 = doubleArg(args["y2"]) else {
                throw AgentDispatchError.invalidArguments("swipe requires x, y, x2, and y2")
            }
            return .swipe(x1: x, y1: y, x2: x2, y2: y2, durationMs: intArg(args["durationMs"]) ?? 300)
        case "type": return .type(text: try string("text", in: args))
        case "fill": return .fill(ref: try string("ref", in: args), text: try string("text", in: args))
        case "key": return .key(code: try string("code", in: args))
        case "button":
            guard let button = OhmDeviceButton(rawValue: try string("button", in: args)) else {
                throw AgentDispatchError.invalidArguments("Unknown button name")
            }
            return .button(button)
        case "rotate":
            guard let o = OhmDeviceOrientation(rawValue: try string("orientation", in: args)) else {
                throw AgentDispatchError.invalidArguments("Unknown orientation")
            }
            return .rotate(o)
        case "openURL": return .openURL(try string("url", in: args))
        case "install": return .installApp(path: try string("path", in: args))
        case "launch":
            return .launchApp(
                bundleID: try string("bundleId", in: args), arguments: args["arguments"] as? [String] ?? [])
        case "terminate": return .terminateApp(bundleID: try string("bundleId", in: args))
        case "appearance":
            guard let a = OhmDeviceAppearance(rawValue: try string("appearance", in: args)) else {
                throw AgentDispatchError.invalidArguments("appearance must be 'light' or 'dark'")
            }
            return .setAppearance(a)
        case "location":
            guard let lat = doubleArg(args["latitude"]), let lon = doubleArg(args["longitude"]) else {
                throw AgentDispatchError.invalidArguments("location requires latitude and longitude")
            }
            return .setLocation(latitude: lat, longitude: lon)
        case "statusBar":
            return .setStatusBar(
                time: args["time"] as? String, batteryLevel: intArg(args["batteryLevel"]),
                wifiBars: intArg(args["wifiBars"]), cellularBars: intArg(args["cellularBars"]))
        case "pbcopy": return .pasteboardCopy(try string("text", in: args))
        case "pbpaste": return .pasteboardPaste
        default: throw AgentDispatchError.invalidArguments("Unknown device action '\(kind)'")
        }
    }

    private func executeToolSearch(args: [String: Any], context: AgentPolicyContext) -> String {
        let rawQuery = (args["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let limit = min(max(Self.intArg(args["limit"]) ?? 8, 1), 30)
        let privateBlocked = AgentToolCatalog.workspaceToolNames
            .union(AgentToolCatalog.orchestrationToolNames)
            .union([
                AgentToolCatalog.requestSecretToolName, "computer", "schedule_task", "vault_new_password",
                "memory_recall", "memory_search", "memory_read", "memory_remember", "memory_forget",
                "activity_recent", "activity_search",
                "device_list", "device_open", "device_snapshot", "device_act", "device_logs", "device_screenshot",
                "device_close",
            ])
        let candidates = AgentToolCatalog.allTools.filter { def in
            guard def.name != "tool_search", def.name != "tool_call" else { return false }
            if let allowedToolNames, !allowedToolNames.contains(def.name) { return false }
            if context.excludedToolNames.contains(def.name) { return false }
            if context.isPrivateSpace && privateBlocked.contains(def.name) { return false }
            return true
        }
        let lowerQuery = rawQuery.lowercased()
        if lowerQuery.isEmpty || lowerQuery == "*" || lowerQuery == "all" {
            let items: [[String: Any]] = candidates.map { def in
                ["name": def.name, "summary": Self.oneLineSummary(pack.description(ofTool: def.name))]
            }
            return OhmJSON.string(["tools": items, "total": items.count])
        }
        let terms =
            lowerQuery
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { !$0.isEmpty }
        let expandedTerms = Self.expandToolSearchTerms(terms)
        var scored: [(score: Int, def: AgentToolDefinition, summary: String)] = []
        for def in candidates {
            let summary = Self.oneLineSummary(pack.description(ofTool: def.name))
            let nameLower = def.name.lowercased()
            let summaryLower = summary.lowercased()
            let schemaLower = def.inputSchemaJSON.lowercased()
            var score = 0
            if nameLower == lowerQuery {
                score += 100
            } else if nameLower.contains(lowerQuery) {
                score += 40
            }
            for term in terms {
                if nameLower == term {
                    score += 60
                } else if nameLower.contains(term) {
                    score += 20
                }
                if summaryLower.contains(term) { score += 8 }
                if schemaLower.contains("\"\(term)\"") {
                    score += 6
                } else if schemaLower.contains(term) {
                    score += 2
                }
            }
            for alias in expandedTerms where nameLower.contains(alias) {
                score += 12
            }
            if score > 0 { scored.append((score, def, summary)) }
        }
        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.def.name < rhs.def.name
        }
        let top = scored.prefix(limit).map { entry -> [String: Any] in
            var item: [String: Any] = [
                "name": entry.def.name,
                "summary": entry.summary,
                "inputSchema": OhmJSON.parseObject(entry.def.inputSchemaJSON) ?? ["type": "object"],
            ]
            if entry.def.isReadOnly { item["readOnly"] = true }
            if entry.def.isDestructive { item["destructive"] = true }
            return item
        }
        var payload: [String: Any] = ["matches": top, "total": scored.count]
        if top.isEmpty {
            payload["available"] = candidates.map(\.name).sorted()
        }
        return OhmJSON.string(payload)
    }

    private static func oneLineSummary(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let dot = trimmed.firstIndex(of: ".") else {
            return trimmed.count <= 160 ? trimmed : String(trimmed.prefix(157)) + "..."
        }
        let firstSentence = String(trimmed[...dot])
        return firstSentence.count <= 160 ? firstSentence : String(firstSentence.prefix(157)) + "..."
    }

    private static func expandToolSearchTerms(_ terms: [String]) -> Set<String> {
        let groups: [(keywords: Set<String>, targets: [String])] = [
            (
                [
                    "sim", "simulator", "ios", "iphone", "ipad", "watchos", "tvos", "visionos", "android", "avd",
                    "emulator", "mobile", "phone",
                ], ["device_"]
            ),
            (
                ["cron", "timer", "remind", "reminder", "recurring", "schedule", "watcher", "poll", "later"],
                ["schedule_task", "watch_job", "watch_pull_request"]
            ),
            (
                ["watch", "job", "jobs", "pid", "process", "background", "exit", "monitor"],
                ["watch_job", "watch_pull_request"]
            ),
            (
                ["pr", "pull", "github", "ci", "checks", "review", "reviews"],
                ["watch_pull_request"]
            ),
            (
                ["fork", "clone", "branch", "merge", "worktree", "handoff"],
                ["thread_fork", "thread_merge_back", "worktree_handoff"]
            ),
            (
                ["secret", "token", "apikey", "api", "pin", "credential", "key", "password", "auth", "login"],
                ["request_secret", "vault_new_password", "browser_sign_in"]
            ),
            (["mac", "desktop", "app", "finder", "notes", "native", "gui"], ["computer"]),
            (["file", "repo", "code", "shell", "bash", "cmd", "command", "folder", "project", "dir"], ["workspace_"]),
            (
                ["subagent", "child", "delegate", "spawn", "worker", "model", "provider"],
                ["delegate_task", "task_", "orchestrator_capabilities", "thread_"]
            ),
            (
                ["debug", "log", "logs", "console", "network", "http", "xhr", "fetch", "error"],
                ["browser_console", "browser_network", "device_logs"]
            ),
            (["remember", "recall", "forget", "note", "notes"], ["memory_"]),
            (
                ["history", "download", "downloads", "reader", "translate", "zoom", "settings", "menu"],
                ["browser_menu"]
            ),
            (
                ["caption", "captions", "video", "audio", "subtitle", "subtitles", "youtube"],
                ["browser_transcript"]
            ),
            (["space", "spaces", "pin", "pinned"], ["browser_spaces"]),
        ]
        var expanded: Set<String> = []
        for term in terms {
            for group in groups where group.keywords.contains(term) {
                expanded.formUnion(group.targets)
            }
        }
        return expanded
    }

    private func executeScheduleTask(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        try requireNonPrivate(context)
        let store = await resolvedScheduledTaskStore()
        let action = try Self.string("action", in: args)
        func requireOwnedTask(_ id: UUID) throws -> OhmScheduledTask {
            guard let task = store.list().first(where: { $0.id == id }) else {
                throw AgentDispatchError.invalidArguments("Scheduled task not found: \(id.uuidString)")
            }
            if let watcherThreadID, task.boundThreadID != watcherThreadID {
                throw AgentDispatchError.blockedByPolicy("Scheduled task belongs to another thread.")
            }
            return task
        }
        func validatedTaskWorkspace(_ raw: String?) async throws -> String? {
            let trimmed = Self.trimmed(raw)
            guard !trimmed.isEmpty else { return nil }
            guard let canonical = OhmWorkspaceService.validatedWorkspaceDirectory(trimmed) else {
                throw AgentDispatchError.blockedByPolicy("Scheduled task workspacePath is not an authorized folder.")
            }
            if let bound = await workspaceService.boundWorkspaceURL,
                let boundCanonical = OhmWorkspaceService.canonicalPath(bound.path),
                !OhmWorkspaceService.isInside(canonical, root: boundCanonical)
            {
                throw AgentDispatchError.blockedByPolicy(
                    "Scheduled task workspacePath must be inside the bound workspace.")
            }
            return canonical
        }
        switch action {
        case "list":
            let all = store.list()
            return try encodeCodable(
                watcherThreadID.map { tid in all.filter { $0.boundThreadID == tid } } ?? all)
        case "create":
            let schedule = try Self.parseTaskSchedule(args)
            let sendMode = try Self.parseTaskSendMode(args["sendMode"]) ?? .queue
            let defaultWorkspace = await workspaceService.boundWorkspaceURL?.path
            let workspacePath = try await validatedTaskWorkspace(args["workspacePath"] as? String) ?? defaultWorkspace
            let task = try store.create(
                title: try Self.string("title", in: args), prompt: try Self.string("prompt", in: args),
                schedule: schedule, enabled: args["enabled"] as? Bool ?? true,
                boundThreadID: watcherThreadID,
                freshSession: args["freshSession"] as? Bool ?? true, sendMode: sendMode,
                workspacePath: workspacePath)
            return try encodeCodable(task)
        case "update":
            let id = try Self.uuidArg("id", in: args)
            _ = try requireOwnedTask(id)
            let schedule = args["scheduleType"] != nil ? try Self.parseTaskSchedule(args) : nil
            let sendMode = try Self.parseTaskSendMode(args["sendMode"])
            let validatedWorkspace = try await validatedTaskWorkspace(args["workspacePath"] as? String)
            let task = try store.update(id: id) { t in
                if let v = args["title"] as? String { t.title = v }
                if let v = args["prompt"] as? String { t.prompt = v }
                if let schedule { t.schedule = schedule }
                if let v = args["enabled"] as? Bool { t.enabled = v }
                if let v = args["freshSession"] as? Bool { t.freshSession = v }
                if let sendMode { t.sendMode = sendMode }
                if let validatedWorkspace { t.workspacePath = validatedWorkspace }
            }
            return try encodeCodable(task)
        case "pause":
            let id = try Self.uuidArg("id", in: args)
            _ = try requireOwnedTask(id)
            return try encodeCodable(try store.pause(id: id))
        case "resume":
            let id = try Self.uuidArg("id", in: args)
            _ = try requireOwnedTask(id)
            return try encodeCodable(try store.resume(id: id))
        case "delete":
            let id = try Self.uuidArg("id", in: args)
            _ = try requireOwnedTask(id)
            try store.delete(id: id)
            return OhmJSON.string(["ok": true, "deleted": id.uuidString])
        case "run_now":
            let id = try Self.uuidArg("id", in: args)
            _ = try requireOwnedTask(id)
            let status = try await store.runNow(id: id)
            return OhmJSON.string(["ok": true, "status": status.rawValue])
        default: throw AgentDispatchError.invalidArguments("Unknown schedule_task action '\(action)'")
        }
    }

    private static func parseTaskSendMode(_ raw: Any?) throws -> OhmScheduledTaskSendMode? {
        guard let raw else { return nil }
        guard let value = raw as? String, let mode = OhmScheduledTaskSendMode(rawValue: value) else {
            throw AgentDispatchError.invalidArguments("sendMode must be 'queue' or 'auto'")
        }
        return mode
    }

    private static func parseTaskSchedule(_ args: [String: Any]) throws -> OhmTaskSchedule {
        let kind = try string("scheduleType", in: args)
        switch kind {
        case "interval":
            guard let seconds = intArg(args["everySeconds"]) else {
                throw AgentDispatchError.invalidArguments("interval requires everySeconds")
            }
            return .interval(everySeconds: seconds)
        case "fixed_time":
            guard let hour = intArg(args["hour"]), let minute = intArg(args["minute"]) else {
                throw AgentDispatchError.invalidArguments("fixed_time requires hour and minute")
            }
            let weekdays = (args["weekdays"] as? [Any])?.compactMap(intArg)
            return .fixedTime(hour: hour, minute: minute, weekdays: weekdays)
        case "once":
            let raw = try string("runAt", in: args)
            guard let date = ISO8601DateFormatter().date(from: raw) else {
                throw AgentDispatchError.invalidArguments("runAt must be ISO-8601")
            }
            return .once(runAt: date)
        default: throw AgentDispatchError.invalidArguments("scheduleType must be interval, fixed_time, or once")
        }
    }

    // MARK: - Vault

    /// Remembers that the tab's site now holds a sign-in, and says in the chat which one was used.
    private func finishVaultUse(
        _ kind: VaultUse.Kind, site: String?, account: String?, tabID: UUID, bridge: any OhmBrowserBridge,
        context: AgentPolicyContext
    ) async {
        let tabURL = await resolveTabURLString(tabID: tabID, bridge: bridge)
        markCredentialed(origin: Self.strictCanonicalOrigin(forURLString: tabURL))
        invalidatePendingGrantsOnMutation()
        if let site { await context.onVaultUsed?(VaultUse(kind: kind, site: site, account: account ?? "")) }
    }

    // MARK: - Browser Tool Implementations

    private static func stringListOrSingle(
        plural: String, singular: String, in args: [String: Any], error: String
    ) throws -> [String] {
        if let list = args[plural] as? [String], !list.isEmpty { return list }
        if let single = args[singular] as? String, !single.isEmpty { return [single] }
        throw AgentDispatchError.invalidArguments(error)
    }

    private func executeSearch(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let queries = try Self.stringListOrSingle(
            plural: "queries", singular: "query", in: args,
            error: "browser_search requires 'query' or non-empty 'queries'")
        try await authorizeOutboundSearch(queries, context: context)
        let limit = max(Self.intArg(args["limit"]) ?? 8, 1)
        let fetchTop = max(Self.intArg(args["fetchTop"]) ?? (queries.count > 1 ? 2 : 3), 0)
        let grep = (args["grep"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let maxChars = max(Self.intArg(args["maxChars"]) ?? (fetchTop > 1 ? 3_800 : 10_000), 1)
        let allowedOrigins = await redirectOrigins(context: context)
        var responses = await BrowserFetchService.searchMany(
            queries: queries, limit: limit, fetchTop: fetchTop, grep: grep, maxChars: maxChars)
        for index in responses.indices where responses[index].fetched != nil {
            await recoverBlockedPages(
                in: &responses[index].fetched!, context: context, maxChars: maxChars, maxLinks: 12,
                allowedOrigins: allowedOrigins)
        }
        finishUntrustedRead(responses.flatMap { $0.hits.map(\.url) }, context: context)
        return args["queries"] != nil ? try encodeCodable(responses) : try encodeCodable(responses[0])
    }

    private func executeFetch(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let rawURLs = try Self.stringListOrSingle(
            plural: "urls", singular: "url", in: args, error: "browser_fetch requires 'url' or non-empty 'urls'")
        for raw in rawURLs {
            if let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)) {
                try await authorizeOutboundURL(url, toolName: "browser_fetch", context: context)
            }
        }
        let isBatch = rawURLs.count > 1
        let maxChars = max(Self.intArg(args["maxChars"]) ?? (isBatch ? 4_500 : 12_000), 1)
        let maxLinks = max(Self.intArg(args["maxLinks"]) ?? (isBatch ? 12 : 40), 0)
        let grep = (args["grep"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowedOrigins = await redirectOrigins(context: context)
        var pages = await BrowserFetchService.fetchMany(
            urls: rawURLs, maxChars: maxChars, maxLinks: maxLinks, grep: grep,
            offset: max(0, Self.intArg(args["offset"]) ?? 0), allowedOrigins: allowedOrigins)
        await recoverBlockedPages(
            in: &pages, context: context, maxChars: max(maxChars, 18_000), maxLinks: maxLinks,
            allowedOrigins: allowedOrigins)
        finishUntrustedRead(pages.map(\.finalURL), context: context)
        return args["urls"] != nil ? try encodeCodable(pages) : try encodeCodable(pages[0])
    }

    /// Marks the turn untrusted and puts the sites of `addresses` in scope, unless it already read a signed-in page.
    private func finishUntrustedRead(_ addresses: [String], context: AgentPolicyContext) {
        scopeTaintGate.markReadUntrusted()
        guard !context.isPrivateSpace, !scopeTaintGate.readCredentialed else { return }
        inScopeOrigins.formUnion(addresses.compactMap { URL(string: $0).flatMap(Self.canonicalOrigin(for:)) })
    }

    /// Reads the pages that turned a plain fetch away in the browser, where the person's sign-ins may let them in.
    private func recoverBlockedPages(
        in pages: inout [BrowserFetchService.FetchedPage], context: AgentPolicyContext, maxChars: Int, maxLinks: Int,
        allowedOrigins: Set<String>?
    ) async {
        guard let bridge, !context.isPrivateSpace, await context.currentPermissions().mode != .look else { return }
        let allowedOrigins = allowedOrigins.map { Set($0.map { $0.lowercased() }) }
        let isAllowed = { @Sendable (url: URL) in
            allowedOrigins?.contains(Self.canonicalOrigin(for: url)?.lowercased() ?? "") ?? true
        }
        let blocked = pages.enumerated().compactMap { index, page -> (Int, String, URL)? in
            // Opened with the person's sign-ins, an address that pays would place an order.
            guard page.needsBrowserFallback == true || [403, 429, 503].contains(page.status),
                let url = URL(string: page.url), !AgentPaymentCheck.pays(opening: url), isAllowed(url)
            else { return nil }
            return (index, page.url, url)
        }
        let recovered = await blocked.concurrentMap {
            index, address, url -> (Int, BrowserFetchService.FetchedPage, Bool)? in
            guard let tab = try? await Self.openUnseen(url, bridge: bridge) else { return nil }
            defer { Task { _ = await bridge.closeTab(id: tab.id) } }
            guard let read = try? await bridge.readPage(tabID: tab.id),
                allowedOrigins == nil || URL(string: read.url).map(isAllowed) == true
            else { return nil }
            let text = read.paragraphs.joined(separator: "\n")
            guard !text.prefix(maxChars).allSatisfy(\.isWhitespace) else { return nil }
            let finalURL = read.url.isEmpty ? address : read.url
            return (
                index,
                BrowserFetchService.FetchedPage(
                    url: address, finalURL: finalURL, status: 200,
                    contentType: "text/html (browser-fallback)", title: read.title,
                    text: text.count > maxChars ? String(text.prefix(maxChars)) + "…" : text,
                    links: Array(read.links.prefix(maxLinks)), truncated: text.count > maxChars, error: nil),
                // The whole text says whether someone is signed in, also where the agent gets less of it.
                SignedInSigns.areShown(in: text, addresses: read.links.map(\.url))
            )
        }
        for (index, page, isCredentialed) in recovered.compactMap({ $0 }) {
            if isCredentialed {
                markCredentialed(origin: Self.strictCanonicalOrigin(forURLString: page.finalURL))
            }
            pages[index] = page
        }
    }

    /// A page only the agent needs, out of the person's tab list where the browser can keep one there.
    private static func openUnseen(_ url: URL, bridge: any OhmBrowserBridge) async throws -> AgentTabSummary {
        do {
            return try await bridge.openHiddenCopy(of: url, like: nil)
        } catch BrowserBridgeError.unsupportedAction {
            return try await bridge.openBackgroundTab(url: url)
        }
    }

    private func executeOpen(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let bridge = try requireBridge()
        let returnSnapshot = (args["returnSnapshot"] as? Bool) ?? true
        let returnRead = (args["returnRead"] as? Bool) ?? false
        guard let rawURLs = args["urls"] as? [String], !rawURLs.isEmpty else {
            return try await openTab(
                rawURL: args["url"] as? String, background: (args["background"] as? Bool) ?? true,
                returnSnapshot: returnSnapshot, returnRead: returnRead, bridge: bridge, context: context)
        }
        var results = [String](repeating: "", count: rawURLs.count)
        var validIndices: [Int] = []
        for (idx, raw) in rawURLs.enumerated() {
            if Self.address(raw) != nil {
                validIndices.append(idx)
            } else {
                results[idx] = OhmJSON.string([
                    "url": raw, "error": "\(AgentDispatchError.invalidArguments("Invalid or missing 'url'"))",
                ])
            }
        }
        for start in stride(from: 0, to: validIndices.count, by: Self.tabsOpenedAtOnce) {
            let wave = Array(validIndices[start..<min(start + Self.tabsOpenedAtOnce, validIndices.count)])
            let opened = await wave.concurrentMap { idx -> (Int, String) in
                let rawURL = rawURLs[idx]
                do {
                    return (
                        idx,
                        try await self.openTab(
                            rawURL: rawURL, background: true, returnSnapshot: returnSnapshot,
                            returnRead: returnRead, bridge: bridge, context: context)
                    )
                } catch {
                    return (idx, OhmJSON.string(["url": rawURL, "error": "\(error)"]))
                }
            }
            for (idx, json) in opened { results[idx] = json }
        }
        return "[" + results.joined(separator: ",") + "]"
    }

    // MARK: - Reading, Copies & Showing

    private static let passageCitation = ":~:text=first%20few%20words"

    private static func readOptions(_ args: [String: Any]) -> AgentPageReadOptions {
        var options = AgentPageReadOptions()
        options.offset = max(0, intArg(args["offset"]) ?? 0)
        options.maxChars = intArg(args["maxChars"])
        options.includesHidden = (args["hidden"] as? Bool) ?? false
        options.fromTop = (args["fromTop"] as? Bool) ?? false
        return options
    }

    /// How to link a place in a page this turn read, as a Markdown example: a bare `#…` for the turn's own tab, the
    /// page's address for any other.
    private func citation(of address: String, tabID: UUID, as place: String) -> String {
        let page = tabID == attachedTabID ? "" : String(address.split(separator: "#").first ?? "")
        return "[words](\(page)#\(place))"
    }

    private func executeTranscript(args: [String: Any]) async throws -> String {
        let (bridge, tabID) = try await tabToUse(from: args)
        let language = (args["language"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(35)) }
        let transcript = try await bridge.transcript(
            tabID: tabID, language: language, offset: max(0, Self.intArg(args["offset"]) ?? 0),
            maxChars: max(Self.intArg(args["maxChars"]) ?? 24_000, 1_000))
        await recordPageRead(
            AgentPageReadResult(
                title: transcript.title, url: transcript.url, paragraphs: transcript.cues.map(\.text), links: []),
            in: tabID)
        var output = OhmJSON.object(transcript) as? [String: Any] ?? [:]
        output["cues"] = transcript.cues.map { ["at": Int($0.at), "text": SecretRedactor.redact($0.text)] }
        output["cite"] = citation(of: transcript.url, tabID: tabID, as: "t=SECONDS")
        if transcript.cues.isEmpty {
            output["note"] =
                transcript.duration == nil && transcript.tracks.isEmpty
                ? "The page has no media with captions to read."
                : "The page hands out no caption text here. If the site shows a transcript of its own, open it in a `browser_copy` and read it there, leaving the person's tab alone."
        }
        return OhmJSON.string(output)
    }

    private func executeCopy(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let bridge = try requireBridge()
        let source: UUID?
        let address: String
        if let raw = args["url"] as? String, !raw.isEmpty {
            source = Self.rawTabID(args) == nil ? nil : try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            address = raw
        } else {
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            source = tabID
            address = await resolveTabURLString(tabID: tabID, bridge: bridge)
        }
        guard let url = Self.address(address) else {
            throw AgentDispatchError.invalidArguments("browser_copy needs a web address or a file's path")
        }
        try await authorizeOpening(url, toolName: "browser_copy", context: context)
        let generation = copyGeneration
        let copy = try await bridge.openHiddenCopy(of: url, like: source ?? attachedTabID)
        // The work that asked for it ended while it loaded.
        guard generation == copyGeneration else {
            _ = await bridge.closeTab(id: copy.id)
            throw AgentDispatchError.sessionStopped
        }
        hiddenCopyIDs.insert(copy.id)
        // Only the turn's own tab stays the default; the copy answers to its ID.
        if attachedTabID == nil, attachedTabIDs.isEmpty { attachedTabID = await bridge.activeTabID() }
        if let attachedTabID { attachedTabIDs.insert(attachedTabID) }
        attachedTabIDs.insert(copy.id)
        if !scopeTaintGate.readCredentialed, let origin = Self.canonicalOrigin(for: url) {
            inScopeOrigins.insert(origin)
        }
        return try await describeOpened(
            copy, returnSnapshot: (args["returnSnapshot"] as? Bool) ?? true,
            returnRead: (args["returnRead"] as? Bool) ?? false, bridge: bridge, context: context)
    }

    private func executeShow(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let (bridge, tabID) = try await tabToUse(from: args, uses: context)
        let target: AgentShowTarget
        if let raw = args["ref"] as? String, !raw.isEmpty {
            target = .ref(latestRefsByTabID[tabID]?.first { Self.refMatches($0, target: raw) }?.raw ?? raw)
        } else if let edge = args["to"] as? String {
            guard edge == "top" || edge == "bottom" else {
                throw AgentDispatchError.invalidArguments("`to` must be top or bottom")
            }
            target = edge == "top" ? .top : .bottom
        } else if let raw = args["place"] as? String, !raw.isEmpty {
            let page = URL(string: await resolveTabURLString(tabID: tabID, bridge: bridge))
            guard let link = URL(string: raw), let reference = PageReference(link: link, in: page) else {
                throw AgentDispatchError.invalidArguments(
                    "`place` must look like #t=1501, #:~:text=first%20words or #element-id")
            }
            guard page.map(reference.isPage) == true else {
                throw AgentDispatchError.invalidArguments(
                    "`place` is on another page. browser_show moves within the tab's page; browser_navigate changes it."
                )
            }
            target = .place(reference.place)
        } else {
            throw AgentDispatchError.invalidArguments("browser_show needs `place`, `ref` or `to`")
        }
        let outcome = try await bridge.show(target, tabID: tabID)
        return OhmJSON.string(["ok": outcome == .shown, "outcome": outcome.rawValue, "tabID": tabID.uuidString])
    }

    private func readOnePage(
        from args: [String: Any], options: AgentPageReadOptions, bridge: any OhmBrowserBridge, includeTabID: Bool
    ) async throws -> [String: Any] {
        let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
        let page = try await bridge.readPage(tabID: tabID, options: options)
        await recordPageRead(page, in: tabID)
        var output = OhmJSON.object(page) as? [String: Any] ?? [:]
        if includeTabID { output["tabID"] = tabID.uuidString }
        output["cite"] = citation(of: page.url, tabID: tabID, as: Self.passageCitation)
        output["signIn"] = await bridge.signInHint(tabID: tabID)
        return output
    }

    private func encodeTelemetry<T: Encodable>(
        _ entries: [T], tabID: UUID, bridge: any OhmBrowserBridge
    ) async throws -> String {
        let tabURL = await resolveTabURLString(tabID: tabID, bridge: bridge)
        recordReadOrigin(Self.strictCanonicalOrigin(forURLString: tabURL))
        return OhmJSON.string(["tabID": tabID.uuidString, "count": entries.count, "entries": OhmJSON.object(entries)])
    }

    private static func mayNavigate(action rawAction: String) -> Bool {
        let lower = rawAction.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.hasSuffix("click") || lower == "accept" || lower == "press" || lower == "submit"
    }

    private static func compactedTree(_ snap: AgentSnapshotResult, previousURL: String) -> String {
        let navigated = !previousURL.isEmpty && snap.url != previousURL
        return compactSnapshotTree(snap.tree, maxChars: (navigated || snap.diff.isEmpty) ? 4000 : 2000)
    }

    private func executeAct(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let (bridge, tabID) = try await tabToUse(from: args, uses: context)
        guard let rawAction = args["action"] as? String, !rawAction.isEmpty else {
            throw AgentDispatchError.invalidArguments("Missing 'action'")
        }
        let returnSnapshot = (args["returnSnapshot"] as? Bool) ?? true
        let previousURL = await resolveTabURLString(tabID: tabID, bridge: bridge)
        let tabsBefore = Set(await visibleTabs(on: bridge).map(\.id))
        let result = try await perform(
            rawAction, args, toolName: "browser_act", tabID: tabID, bridge: bridge, context: context)
        if returnSnapshot, result.ok, !context.isPrivateSpace {
            let lowerAction = rawAction.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            await settleAfterAction(mayNavigate: Self.mayNavigate(action: rawAction), tabID: tabID, bridge: bridge)
            // A page it opened is where the work goes on.
            let opened = await visibleTabs(on: bridge).filter { !tabsBefore.contains($0.id) }
            var after = try? await captureAndRecordSnapshot(tabID: tabID, bridge: bridge, context: context)
            // A page says what it did with a file once it has sent it.
            for _ in 0..<10 where lowerAction == "upload" && after?.diff.isEmpty == true && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                after = try? await captureAndRecordSnapshot(tabID: tabID, bridge: bridge, context: context)
            }
            if let snap = after {
                let navigated = !previousURL.isEmpty && snap.url != previousURL
                var payload: [String: Any] = [
                    "ok": result.ok, "ref": result.ref, "action": result.action, "generation": snap.generation,
                    "refsCount": snap.refsCount,
                ]
                if !opened.isEmpty {
                    payload["openedTabs"] = opened.map {
                        ["id": $0.id.uuidString, "title": $0.title, "url": $0.urlString]
                    }
                }
                if !result.detail.isEmpty { payload["detail"] = result.detail }
                if !snap.url.isEmpty { payload["url"] = snap.url }
                if !snap.title.isEmpty { payload["title"] = snap.title }
                if !snap.diff.isEmpty {
                    payload["diff"] = Self.compactSnapshotTree(snap.diff, maxChars: Self.outlineChars)
                }
                if navigated {
                    payload["tree"] = Self.compactedTree(snap, previousURL: previousURL)
                } else if snap.diff.isEmpty {
                    payload["unchanged"] = true
                }
                return OhmJSON.string(payload)
            }
        }
        return try encodeCodable(result)
    }

    /// One action as its arguments give it: on a ref, at a point, or as the answer to the page's dialog.
    private func perform(
        _ rawAction: String, _ args: [String: Any], toolName: String, tabID: UUID, bridge: any OhmBrowserBridge,
        context: AgentPolicyContext
    ) async throws -> AgentActResult {
        let action = rawAction.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if action == "accept" || action == "dismiss" {
            return try await answerDialog(
                action, text: args["text"] as? String, toolName: toolName, tabID: tabID, bridge: bridge,
                context: context)
        }
        func point(_ x: String, _ y: String) -> CGPoint? {
            guard let x = Self.doubleArg(args[x]), let y = Self.doubleArg(args[y]) else { return nil }
            return CGPoint(x: x, y: y)
        }
        let toRef = (args["toRef"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        var place = AgentActPlace(
            at: point("x", "y"), to: point("toX", "toY"),
            toRef: toRef.map { raw in latestRefsByTabID[tabID]?.first { Self.refMatches($0, target: raw) }?.raw ?? raw }
        )
        guard action != "drag" || place.to != nil || place.toRef != nil else {
            throw AgentDispatchError.invalidArguments("drag needs `toRef`, or `toX` and `toY`")
        }
        let ref: String
        if let given = args["ref"] as? String, !given.isEmpty {
            ref = given
        } else if place.at != nil || action == "press" || action == "type" {
            // Keys with no place of their own go to whatever has the keyboard, as in a drawing or a game.
            let found = try await bridge.ref(at: place.at, tabID: tabID)
            place.found = found
            ref = found.raw
        } else {
            throw AgentDispatchError.invalidArguments("Give `ref`, or `x` and `y`")
        }
        let text = try await resolveActionText(
            rawAction: rawAction, args: args, tabID: tabID, bridge: bridge, context: context)
        return try await performValidatedAction(
            toolName: toolName, tabID: tabID, ref: ref, rawAction: rawAction, text: text,
            clearFirstOverride: args["clearFirst"] as? Bool, place: place, bridge: bridge, context: context)
    }

    /// Answers the page's dialog. Accepting one is what its question says it is.
    private func answerDialog(
        _ action: String, text: String?, toolName: String, tabID: UUID, bridge: any OhmBrowserBridge,
        context: AgentPolicyContext
    ) async throws -> AgentActResult {
        guard let question = await bridge.pageQuestion(tabID: tabID) else {
            throw AgentDispatchError.invalidArguments("The page shows no dialog.")
        }
        if action == "accept" {
            let tabURL = await resolveTabURLString(tabID: tabID, bridge: bridge)
            let domain = URL(string: tabURL)?.host ?? ""
            let origin = Self.strictCanonicalOrigin(forURLString: tabURL)
            // The dialog holds the page up, so what it last showed says whether this pays.
            let check = AgentPaymentCheck(
                url: tabURL, title: "", text: latestTreeByTabID[tabID] ?? "", hasCardFields: false)
            let pays = check.pays(
                action: "click", text: nil, control: .init(name: question, role: "button", isSubmit: true))
            let carried = signedInTextCarried(by: [text ?? ""], to: origin, target: origin ?? domain)
            try await requireHighImpactGrant(
                AgentApprovalRequest(
                    toolName: toolName, domain: domain,
                    actionSummary: pays
                        ? Self.paymentApprovalTitle(amount: check.amount, targetName: question, domain: domain)
                        : "Answer “\(question.prefix(120))” on \(domain) with OK",
                    reversibility: pays ? .irreversible : .siteCanUndo, tabID: tabID, detail: text,
                    targetOrigin: origin,
                    kind: pays ? .pay : .submit, signedInTextSource: carried?.site, reason: carried?.reason(to: domain)),
                tabID: nil, ref: nil, context: context)
        }
        try await checkStillAllowed(toolName, context: context)
        return try await bridge.act(
            tabID: tabID, ref: "", action: action, text: text, clearFirst: false, expectedGeneration: nil,
            place: AgentActPlace())
    }

    /// Lists what Ohm's own menus, downloads, history and saved pages hold, or runs a command.
    private func executeMenu(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let bridge = try requireBridge()
        try requireNonPrivate(context)
        let query = (args["query"] as? String) ?? ""
        let list = (args["list"] as? String) ?? "commands"
        guard let name = (args["do"] as? String).flatMap({ $0.isEmpty ? nil : $0 }) else {
            guard list == "commands" else {
                markPrivate("the person's \(list)")
                scopeTaintGate.markReadUntrusted()
                return try await bridge.library(
                    list, matching: query, offset: max(0, Self.intArg(args["offset"]) ?? 0),
                    limit: Self.listLimit(args["limit"]))
            }
            let tabID =
                Self.rawTabID(args) == nil ? nil : try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            return try encodeCodable(
                await bridge.menuCommands(tabID: tabID).filter {
                    query.isEmpty || "\($0.name) \($0.title)".localizedCaseInsensitiveContains(query)
                })
        }
        try enforceTrustDial(toolName: "browser_act", mode: await context.currentPermissions().mode)
        let tabID = Self.rawTabID(args) == nil ? nil : try await tabToUse(from: args, uses: context).1
        let commands = try await bridge.menuCommands(tabID: tabID)
        guard
            let command = commands.first(where: { $0.name == name })
                ?? commands.first(where: { $0.title.caseInsensitiveCompare(name) == .orderedSame })
        else {
            throw AgentDispatchError.invalidArguments(
                "“\(name)” can't be done here now. List the commands for this tab to see what can.")
        }
        try await authorize(
            AgentApprovalRequest(
                toolName: "browser_menu", domain: "", actionSummary: command.title,
                reversibility: command.isDestructive ? .irreversible : .ohmCanUndo, tabID: tabID,
                kind: command.isDestructive ? .delete : .draft),
            asksAlways: command.isDestructive, context: context)
        for _ in 0..<max(1, Self.intArg(args["times"]) ?? 1) {
            try await checkStillAllowed("browser_act", context: context)
            try await bridge.runMenuCommand(command.name, tabID: tabID)
        }
        invalidatePendingGrantsOnMutation()
        return OhmJSON.string(["ok": true, "did": command.title])
    }

    /// `snap` from line `offset` on, as far as one answer goes. Omits raw `refs` metadata
    /// unless explicitly requested so normal snapshots stay compact for LLM context.
    private func part(of snap: AgentSnapshotResult, from offset: Int, includeRefs: Bool = false) -> [String: Any] {
        var output: [String: Any] = [
            "generation": snap.generation, "url": snap.url, "refsCount": snap.refsCount,
        ]
        if !snap.title.isEmpty { output["title"] = snap.title }
        if includeRefs, !snap.refs.isEmpty {
            output["refs"] = OhmJSON.object(snap.refs)
        }
        guard offset > 0 || snap.tree.count > Self.outlineChars else {
            output["tree"] = snap.tree
            if !snap.diff.isEmpty { output["diff"] = snap.diff }
            return output
        }
        let lines = snap.tree.split(separator: "\n", omittingEmptySubsequences: false)
        var (kept, size) = ([Substring](), 0)
        for line in lines.dropFirst(offset) where size + line.count <= Self.outlineChars || kept.isEmpty {
            kept.append(line)
            size += line.count + 1
            if size > Self.outlineChars { break }
        }
        output["tree"] = kept.joined(separator: "\n")
        if offset + kept.count < lines.count { output["nextOffset"] = offset + kept.count }
        return output
    }

    private func executeBatch(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let (bridge, tabID) = try await tabToUse(from: args, uses: context)
        guard let rawActions = args["actions"] as? [[String: Any]], !rawActions.isEmpty else {
            throw AgentDispatchError.invalidArguments("Missing or empty 'actions' array")
        }
        let previousURL = await resolveTabURLString(tabID: tabID, bridge: bridge)
        var results: [[String: Any]] = []
        var completedCount = 0
        var stopErrorMessage: String?
        var ranInteractiveTrigger = false

        for (index, step) in rawActions.enumerated() {
            do {
                try Task.checkCancellation()
                try enforceTrustDial(toolName: "browser_act", mode: await context.currentPermissions().mode)
                await configureScopeTaintGate(context: context)
                try await enforceDrivingSession(for: "browser_act", context: context)
                guard let rawAction = step["action"] as? String, !rawAction.isEmpty else {
                    throw AgentDispatchError.invalidArguments("Missing 'action' at batch step \(index)")
                }
                let stepResult = try await perform(
                    rawAction, step, toolName: "browser_batch", tabID: tabID, bridge: bridge, context: context)
                if Self.mayNavigate(action: rawAction) { ranInteractiveTrigger = true }
                var stepEntry: [String: Any] = [
                    "index": index, "ok": stepResult.ok, "ref": stepResult.ref, "action": stepResult.action,
                ]
                if !stepResult.detail.isEmpty { stepEntry["detail"] = stepResult.detail }
                results.append(stepEntry)
                if !stepResult.ok {
                    stopErrorMessage =
                        stepResult.detail.isEmpty ? "Action failed at batch step \(index)" : stepResult.detail
                    break
                }
                completedCount += 1
            } catch {
                stopErrorMessage = "\(error)"
                break
            }
        }

        var finalSnap: AgentSnapshotResult?
        // A stopped turn leaves its page alone.
        if !context.isPrivateSpace, !Task.isCancelled {
            if completedCount > 0 {
                await settleAfterAction(mayNavigate: ranInteractiveTrigger, tabID: tabID, bridge: bridge)
            }
            finalSnap = try? await captureAndRecordSnapshot(tabID: tabID, bridge: bridge, context: context)
        }
        let resolvedURL = finalSnap?.url ?? previousURL
        let navigated = !previousURL.isEmpty && !resolvedURL.isEmpty && resolvedURL != previousURL
        var payload: [String: Any] = [
            "ok": stopErrorMessage == nil, "completedCount": completedCount, "totalCount": rawActions.count,
            "results": results, "refsCount": finalSnap?.refsCount ?? 0,
        ]
        if !resolvedURL.isEmpty { payload["url"] = resolvedURL }
        if let title = finalSnap?.title, !title.isEmpty { payload["title"] = title }
        if let finalSnap {
            if !finalSnap.diff.isEmpty {
                payload["diff"] = Self.compactSnapshotTree(finalSnap.diff, maxChars: Self.outlineChars)
            }
            if navigated {
                payload["tree"] = Self.compactedTree(finalSnap, previousURL: previousURL)
            } else if finalSnap.diff.isEmpty {
                payload["unchanged"] = true
            }
        }
        if let stopErrorMessage {
            payload["error"] = stopErrorMessage
            throw RichToolError.stopped(contentJSON: OhmJSON.string(payload))
        }
        return OhmJSON.string(payload)
    }

    // MARK: - Memory Tool Implementations

    private static func activityFilter(_ args: [String: Any]) -> (limit: Int, since: Date?, app: String?) {
        let limit = max(1, min(intArg(args["limit"]) ?? 20, 100))
        let since = doubleArg(args["sinceHours"]).map { Date().addingTimeInterval(-max(0, $0) * 3_600) }
        let app = (args["app"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (limit, since, app?.isEmpty == true ? nil : app)
    }

    private func executeActivityRecent(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let access = context.effectiveMemoryAccess
        guard !access.isPrivateSpace else { return "[]" }
        let f = Self.activityFilter(args)
        return try encodeCodable(
            try await ActivityMemoryStore.shared.recent(limit: f.limit, since: f.since, app: f.app, context: access))
    }

    private func executeActivitySearch(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let access = context.effectiveMemoryAccess
        guard !access.isPrivateSpace else { return "[]" }
        let f = Self.activityFilter(args)
        return try encodeCodable(
            try await ActivityMemoryStore.shared.search(
                query: try Self.string("query", in: args),
                limit: f.limit, since: f.since, app: f.app, context: access))
    }

    private func executeMemoryRecall(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let access = context.effectiveMemoryAccess
        guard !access.isPrivateSpace else { return "[]" }
        let query = ((args["query"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { throw AgentDispatchError.invalidArguments("Missing 'query'") }
        let limit = max(Self.intArg(args["limit"]) ?? 10, 1)
        let requested = Set(((args["sources"] as? [String]) ?? []).compactMap(RecallHit.Source.init(rawValue:)))
        let sources = requested.isEmpty ? Set(RecallHit.Source.allCases) : requested
        var lists: [[RecallHit]] = []
        if sources.contains(.memoryBlock), let memoryVault {
            lists.append((try? await memoryVault.recall(query: query, context: access, limit: limit)) ?? [])
        }
        let browserSources = sources.subtracting([.memoryBlock])
        if !browserSources.isEmpty, let bridge {
            lists += await bridge.recall(query: query, sources: browserSources, access: access, limit: limit)
            scopeTaintGate.markReadUntrusted()
        }
        return try encodeCodable(RecallHit.fuse(lists, limit: limit))
    }

    private func executeMemorySearch(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let access = context.effectiveMemoryAccess
        guard !access.isPrivateSpace, let memoryVault else { return "[]" }
        let query = try Self.string("query", in: args)
        let limit = max(1, Self.intArg(args["limit"]) ?? 10)
        let hits = try await memoryVault.searchWithLegacyFallback(query: query, context: access, limit: limit)
        return try encodeCodable(hits)
    }

    private func executeMemoryRead(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let (memoryVault, access) = try requireMemoryVault(context: context)
        if let id = args["id"] as? String, !id.isEmpty {
            return try await readApprovedNote(id: id, path: nil, vault: memoryVault, access: access)
        }
        guard let rawPath = args["path"] as? String, !rawPath.isEmpty else {
            throw AgentDispatchError.invalidArguments("Missing 'path'")
        }
        guard !rawPath.contains("\0"), !rawPath.contains("\\"), !rawPath.hasPrefix("/") else {
            throw AgentDispatchError.invalidArguments("Invalid memory path '\(rawPath)'")
        }
        let trimmed = rawPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let segments = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard !trimmed.isEmpty, !segments.contains("..") else {
            throw AgentDispatchError.invalidArguments("Invalid memory path '\(rawPath)'")
        }
        if let notePath = MemoryNotePath(relativePath: trimmed) {
            guard let file = try await memoryVault.readApprovedNote(at: notePath.relativePath, context: access) else {
                throw AgentDispatchError.invalidArguments(
                    "No approved memory note \(notePath.relativePath) in this Space")
            }
            return encodeNote(file)
        }
        let path = try MemoryVault.canonicalizeRelativePath(rawPath)
        let content = try await memoryVault.readFile(relativePath: path, isPrivateSpace: false)
        return OhmJSON.string(["path": path, "content": content ?? ""])
    }

    private func executeMemoryRemember(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let (memoryVault, access) = try requireMemoryVault(context: context)
        guard let text = args["text"] as? String, !text.isEmpty else {
            throw AgentDispatchError.invalidArguments("Missing 'text'")
        }
        let host = MemoryAccessContext.normalizedHost(args["host"] as? String)
        let kind =
            (args["kind"] as? String).flatMap(MemoryBlockMetadata.Kind.init(rawValue:))
            .flatMap { $0 == .episode ? nil : $0 } ?? (host == nil ? .note : .playbook)
        let scope: MemoryBlockMetadata.Scope =
            host.map { .site(origin: nil, host: $0) } ?? access.spaceID.map { .space(id: $0) } ?? .global
        let sourceRef =
            (args["sourceURL"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? access.turnID.map { "turn/\($0.uuidString.lowercased())" }
        let record =
            context.isHumanDirectAction
            ? try await memoryVault.rememberNote(text, kind: kind, scope: scope, context: access, sourceRef: sourceRef)
            : try await memoryVault.proposeNote(text, kind: kind, scope: scope, context: access, sourceRef: sourceRef)
        guard let record else { throw AgentDispatchError.privateSpaceMemoryBlocked }
        return OhmJSON.string([
            "id": record.metadata.id, "path": record.relativePath, "approved": record.isApproved,
            "pendingReview": !record.isApproved, "approvalDigest": record.approvalDigest,
        ])
    }

    private func executeMemoryForget(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let (memoryVault, access) = try requireMemoryVault(context: context)
        guard let id = args["id"] as? String, !id.isEmpty else {
            throw AgentDispatchError.invalidArguments("Missing 'id'")
        }
        guard let note = try await memoryVault.readNote(blockID: id, context: access) else {
            throw AgentDispatchError.invalidArguments("No memory note \(id) in this Space")
        }
        // Only a window of the person's offers a way back, and only a note the journal has room for has one.
        let undoable =
            if await bridge?.offersUndo == true {
                (try? await memoryVault.isForgetUndoable(blockID: id, context: access)) ?? false
            } else { false }
        if !context.isHumanDirectAction {
            try await authorize(
                AgentApprovalRequest(
                    toolName: "memory_forget", domain: "", actionSummary: "Forget “\(note.title)” from memory",
                    reversibility: undoable ? .ohmCanUndo : .irreversible),
                asksAlways: true, context: context)
        }
        // The person allowed what they could take back, and their window may have closed meanwhile.
        if undoable, await bridge?.offersUndo != true {
            throw AgentDispatchError.blockedByPolicy("Nothing can offer to undo this any more, so the note stays.")
        }
        let outcome = try await memoryVault.forgetNote(
            blockID: id, context: access, allowUnjournaledOversize: !undoable)
        guard outcome.forgotten else {
            throw AgentDispatchError.invalidArguments("No memory note \(id) in this Space")
        }
        if undoable, let transactionID = outcome.transactionID {
            await bridge?.offerUndo(ofForgetting: note.title) {
                try await memoryVault.undo(transactionID: transactionID, context: access)
            }
        }
        return OhmJSON.string(["ok": true, "id": id, "undoable": undoable])
    }

    // MARK: - Space Setup

    /// Sets up one Space in one step the person answers once: what it still lacks is worked out, asked about whole and
    /// then done, or nothing is.
    private func executeSpaceSetup(args: [String: Any], bridge: any OhmBrowserBridge, context: AgentPolicyContext)
        async throws -> String
    {
        try requireNonPrivate(context)
        var setup = try SpaceSetup(arguments: args)
        guard setup.note == nil || memoryVault != nil else {
            throw AgentDispatchError.invalidArguments("Memory vault unavailable")
        }
        var newFolder: String?
        if let raw = setup.chat?.folder {
            let folder = try await workspaceService.folderForChat(raw)
            setup.chat?.folder = folder.path
            newFolder = folder.isApproved ? nil : folder.path
        }

        var (changes, current) = try await missing(from: setup, bridge: bridge)
        guard !changes.isEmpty else { return try encodeCodable(SpaceSetupReport(changes, of: current)) }
        try enforceTrustDial(toolName: Self.spaceSetupGate, mode: await context.currentPermissions().mode)
        let isApproved = changes.isOnlyLook ? false : try await authorizeSpaceSetup(changes, context: context)
        if let newFolder, changes.chat != nil {
            if isApproved {
                _ = await workspaceService.approveUserSelectedFolder(newFolder)
            } else {
                setup.chat?.folder = try await workspaceService.askForChatFolder(newFolder, context: context)
                changes = try await missing(from: setup, bridge: bridge).changes
            }
        }
        try await checkStillAllowed(Self.spaceSetupGate, context: context)
        // Only what was asked about is done.
        guard try await missing(from: setup, bridge: bridge).changes == changes else {
            throw AgentDispatchError.blockedByPolicy("The Space changed before this could be done. Try again.")
        }

        let trustsNote = !scopeTaintGate.readUntrusted
        return try encodeCodable(
            await bridge.setUpSpace(changes) { [memoryVault, changes, setup] spaceID in
                guard changes.note != nil, let memoryVault, let note = setup.memoryNote(in: spaceID) else { return nil }
                _ =
                    trustsNote
                    ? try await memoryVault.rememberNote(
                        note.text, kind: .note, scope: note.scope, context: note.access, id: note.id)
                    : try await memoryVault.proposeNote(
                        note.text, kind: .note, scope: note.scope, context: note.access, id: note.id)
                return (
                    SpaceSetupReport.Item(
                        id: note.id, status: trustsNote ? "remembered" : "waits for the person's review"),
                    { _ = try? await memoryVault.forget(blockID: note.id, context: note.access) }
                )
            })
    }

    /// What `setup` still changes, from how the Space is now.
    private func missing(from setup: SpaceSetup, bridge: any OhmBrowserBridge) async throws -> (
        changes: SpaceSetupChanges, current: AgentSpaceContents?
    ) {
        let hasChat = setup.chat != nil
        var space = try await bridge.spaceContents(of: setup.space, includingChats: hasChat)
        // A Space this setup renamed before.
        if space == nil, let name = setup.name {
            space = try await bridge.spaceContents(of: name, includingChats: hasChat)
        }
        var noteID: String?
        if let space, let note = setup.memoryNote(in: space.id) {
            noteID = try await memoryVault?.readNote(blockID: note.id, context: note.access)?.metadata.id
        }
        let changes = SpaceSetupChanges(
            setup, in: space, noteID: noteID, partner: space == nil ? await bridge.spaceToShare() : nil)
        return (changes, space)
    }

    /// Asks about all of `changes` at once, as the person's mode says. Answers whether they approved it themselves.
    private func authorizeSpaceSetup(_ changes: SpaceSetupChanges, context: AgentPolicyContext) async throws -> Bool {
        let question = changes.question
        guard question.count <= SpaceSetup.maximumQuestion else {
            throw AgentDispatchError.invalidArguments("Too much for one question to the person. Set it up in parts.")
        }
        var source: String?
        var reason: String?
        // A new chat takes its first message for the person's own words, so one written after a page was read is theirs to
        // check in every mode.
        if changes.chat?.message != nil, scopeTaintGate.readUntrusted {
            source = lastReadOrigin ?? "a page"
            reason = "The agent read a page before it wrote the chat's message."
        }
        for page in changes.added {
            let origin = URL(string: page.url).flatMap(Self.canonicalOrigin) ?? page.url
            guard let carried = signedInTextCarried(by: [page.url], to: origin, target: origin) else { continue }
            (source, reason) = (carried.site, carried.reason(to: origin))
            break
        }
        return try await authorize(
            AgentApprovalRequest(
                toolName: "browser_spaces", domain: "", actionSummary: question, reversibility: .ohmCanUndo,
                signedInTextSource: source, reason: reason),
            asksAlways: true, context: context)
    }

    // MARK: - Computer Use

    private func runComputerAction(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let bridge = try requireBridge()
        guard let action = (args["action"] as? String).flatMap({ BrowserComputerAction(rawValue: $0.lowercased()) })
        else {
            let known = BrowserComputerAction.allCases.map(\.rawValue).joined(separator: ", ")
            throw AgentDispatchError.invalidArguments("computer `action` must be one of \(known)")
        }
        let arguments = try action.validatedArguments(
            Self.jsonDecoder.decode([String: JSONValue].self, from: Data(OhmJSON.string(args).utf8)))
        guard arguments["app"] != nil || arguments["bundleId"] != nil else {
            // Which apps and windows are open, which says nothing of what is in them.
            let payload = try await bridge.computerAction(action: action.rawValue, arguments: arguments)
            if action != .apps { scopeTaintGate.markReadUntrusted() }
            return payload
        }
        await withCheckedContinuation { computerUse.enter($0) }
        defer { computerUse.leave() }
        var allowed: ComputerApp?
        let payload =
            action == .steps
            ? try await runComputerSteps(arguments, allowed: &allowed, bridge: bridge, context: context)
            : try await useComputer(action, arguments, allowed: &allowed, bridge: bridge, context: context)
        guard !action.isReadOnly, let allowed else { return payload }
        return await addingWhatChanged(to: payload, in: allowed, after: action, arguments, bridge: bridge)
    }

    /// `payload` with what its action left on screen, so an agent needn't ask again: what changed, or all of it when it
    /// hasn't seen the app. It waits for the app to come to rest, as a person does before they look.
    private func addingWhatChanged(
        to payload: String, in app: ComputerApp, after action: BrowserComputerAction, _ arguments: [String: JSONValue],
        bridge: any OhmBrowserBridge
    ) async -> String {
        let opens = action == .open || BrowserComputerAction.steps(in: arguments).contains { $0.action == .open }
        let windowID = arguments["windowId"]?.intValue
        guard arguments["nodes"]?.boolValue != true, var reply = OhmJSON.parseObject(payload), reply["items"] == nil
        else { return payload }
        let target = arguments.filter { ["app", "bundleId", "windowId"].contains($0.key) }
        let began = ContinuousClock.now
        var changed = began
        var last: String?
        while computerUse.gate.acts, !Task.isCancelled {
            // One that just launched has nothing to read yet.
            let tree = try? await bridge.computerAction(action: "tree", arguments: target)
            guard tree != nil || opens else { break }
            let isAtRest = tree == last
            last = tree
            let waited = ContinuousClock.now - began
            let hasCome =
                tree.map {
                    opens ? $0.contains(#""AXWindow""#) : !computerTrees.isShown($0, of: app, windowID: windowID)
                } ?? false
            if !isAtRest { changed = .now }
            let patience: Duration = .milliseconds(hasCome ? 1_500 : opens ? 6_000 : 350)
            if isAtRest && hasCome || waited > patience { break }
            // One that runs without a window says no more however long it is given.
            if tree != nil, isAtRest, .now - changed > .milliseconds(800) { break }
            try? await Task.sleep(for: .milliseconds(80))
        }
        guard let last else { return payload }
        scopeTaintGate.markReadUntrusted()
        scopeTaintGate.markReadCredentialed()
        let seen = computerTrees.answer(last, of: app, windowID: windowID, isFull: false)
        reply.merge(OhmJSON.parseObject(seen) ?? [:]) { $1 }
        // How it was done is only news when the app came forward.
        if reply["method"] as? String != ComputerOutcome.Method.front.rawValue { reply["method"] = nil }
        for key in ["unchanged", "bundleId", "name", "pid", "isActive"] { reply[key] = nil }
        return OhmJSON.string(reply)
    }

    /// Runs one action on an app, once the person allows it and macOS does. `allowed` is the app they already allowed
    /// in this call, and `call` the call the action is a step of.
    private func useComputer(
        _ action: BrowserComputerAction, _ given: [String: JSONValue], of call: [String: JSONValue]? = nil,
        allowed: inout ComputerApp?, bridge: any OhmBrowserBridge, context: AgentPolicyContext
    ) async throws -> String {
        let arguments = try computerTrees.placingOnScreen(given)
        // The names the agent gave can be refused before anything looks for the app.
        try computerUse.propose(ComputerTarget(arguments))
        if !action.isReadOnly { try await enforceDrivingSession(for: Self.computerControlGate, context: context) }
        var found: ComputerTarget
        var answered: ComputerTarget?
        // The app and what the action presses are found again after every answer, which can take minutes, so the
        // person's yes covers only what they were asked about.
        while true {
            found = try await bridge.computerTarget(action: action, arguments: arguments) ?? ComputerTarget(arguments)
            try computerUse.propose(found)
            if action == .screenshot, arguments["picture"]?.boolValue != true,
                computerTrees.reasonAgainstPicture(of: found.app) != nil
            {
                // The outline answers instead, unless it turns out to say little.
                let outline = try await useComputer(
                    .tree, arguments.filter { ["app", "bundleId", "windowId"].contains($0.key) }, of: call,
                    allowed: &allowed, bridge: bridge, context: context)
                guard let reason = computerTrees.reasonAgainstPicture(of: found.app) else { continue }
                return OhmJSON.string((OhmJSON.parseObject(outline) ?? [:]).merging(["note": reason]) { $1 })
            }
            if found.missing != nil || allowed != found.app {
                try await askAbout(found, for: call, bridge: bridge, context: context)
                allowed = found.app
                continue
            }
            if action.isReadOnly || answered == found { break }
            try await authorizeComputer(action, arguments, on: found, of: call, context: context)
            answered = found
        }
        computerUse.approve()
        if found.missing == nil { computerUse.permit() }
        await bridge.showComputerUse(
            ComputerUse(app: found.app, chatID: computerUse.chatID) { [weak self] in await self?.stopComputerTask() })
        try computerUse.act()
        let payload =
            action == .wait
            ? try await waitForComputer(arguments, in: found.app, bridge: bridge)
            : try await bridge.computerAction(action: action.rawValue, arguments: arguments)
        scopeTaintGate.markReadUntrusted()
        if action.isReadOnly { markPrivate(found.app.name) } else { invalidatePendingGrantsOnMutation() }
        if action == .screenshot {
            computerTrees.keepPicture(payload, of: arguments)
            return try saveComputerScreenshot(payload)
        }
        guard action == .tree || action == .wait else { return payload }
        // A script reads the nodes itself, so its agent hasn't seen them.
        let isScript = arguments["nodes"]?.boolValue == true
        let outline = computerTrees.answer(
            payload, of: found.app, windowID: arguments["windowId"]?.intValue,
            isFull: arguments["full"]?.boolValue == true, isShown: !isScript)
        return isScript ? payload : outline
    }

    /// The app's controls once `text` shows in them, or is `gone`, or once anything changed, looking a few times a
    /// second. Time running out is no failure: the agent sees what is there.
    private func waitForComputer(
        _ arguments: [String: JSONValue], in app: ComputerApp, bridge: any OhmBrowserBridge
    ) async throws -> String {
        let target = arguments.filter { ["app", "bundleId", "windowId"].contains($0.key) }
        let text = arguments["text"]?.stringValue
        let isGone = arguments["gone"]?.boolValue == true
        let deadline = ContinuousClock.now + .seconds(max(0, arguments["seconds"]?.doubleValue ?? 10))
        while true {
            let tree = try await bridge.computerAction(action: "tree", arguments: target)
            let isThere =
                text.map { ComputerTreeMemory.shows($0, in: tree) != isGone }
                ?? !computerTrees.isShown(tree, of: app, windowID: arguments["windowId"]?.intValue)
            if isThere || ContinuousClock.now >= deadline { return tree }
            try await Task.sleep(for: .milliseconds(300))
            guard computerUse.gate.acts else { throw AgentDispatchError.sessionStopped }
        }
    }

    /// Asks whether agents may use the app of `target` at all, or for what macOS wants for it. What the person answered
    /// before decides, so this comes ahead of the permission mode, which knows nothing of apps.
    private func askAbout(
        _ target: ComputerTarget, for call: [String: JSONValue]?, bridge: any OhmBrowserBridge,
        context: AgentPolicyContext
    ) async throws {
        let question = ComputerQuestion(
            app: target.app, subject: target.missing.map { .permission($0) } ?? .use, chatID: computerUse.chatID)
        try computerUse.checkDeclined(question)
        var request = AgentApprovalRequest(
            toolName: "computer", domain: "", actionSummary: "Use \(target.app.name)", reversibility: .siteCanUndo,
            detail: call.map(BrowserComputerAction.stepSummary), scopeTaint: scopeTaintGate)
        request.computer = question
        guard let handler = context.approvalHandler else { throw AgentDispatchError.approvalRequired(request) }
        guard await waitingForPerson({ await handler(request) }) else { throw computerUse.decline(question) }
        if let missing = target.missing, !(await bridge.grantComputerPermission(missing)) {
            throw computerUse.decline(question)
        }
    }

    /// Weighs one action in an app the person allowed as any other of its kind: a payment, a command, or text from a
    /// signed-in page on its way there. Everything else in the app is what they allowed.
    private func authorizeComputer(
        _ action: BrowserComputerAction, _ arguments: [String: JSONValue], on target: ComputerTarget,
        of call: [String: JSONValue]?, context: AgentPolicyContext
    ) async throws {
        let app = target.app.name
        let texts = BrowserComputerAction.texts(typedBy: arguments) + (call.map(BrowserComputerAction.texts) ?? [])
        let carried = action.entersText ? signedInTextCarried(by: texts, to: nil, target: target.app.bundleID) : nil
        // Terminal and the like run commands, which Ask waits for each time.
        let runsCommands = target.protection == .alwaysAsk
        guard runsCommands || target.pays || carried != nil else { return }
        var request = AgentApprovalRequest(
            toolName: "computer", domain: "",
            actionSummary: action.approvalSummary(arguments, pressing: target.presses.first),
            reversibility: runsCommands || target.pays ? .irreversible : .siteCanUndo,
            detail: call.map(BrowserComputerAction.stepSummary),
            kind: target.pays ? .pay : runsCommands ? .command : .submit, signedInTextSource: carried?.site,
            reason: carried?.reason(to: app))
        request.appName = app
        try await requireHighImpactGrant(request, tabID: nil, ref: nil, context: context)
        if let carried { approvedTextRoutes.insert(TextRoute(source: carried.site, target: target.app.bundleID)) }
    }

    /// Runs the steps of `call` in order, up to the first that fails. A stop ends them before the next one.
    private func runComputerSteps(
        _ call: [String: JSONValue], allowed: inout ComputerApp?, bridge: any OhmBrowserBridge,
        context: AgentPolicyContext
    ) async throws -> String {
        let steps = BrowserComputerAction.steps(in: call)
        var results: [Any] = []
        for (index, step) in steps.enumerated() {
            do {
                let payload = try await useComputer(
                    step.action, step.arguments, of: call, allowed: &allowed, bridge: bridge, context: context)
                // Only what a step has to tell is worth its words, and the outline that follows tells what opened.
                if step.action == .open { continue }
                let result = OhmJSON.parseObject(payload) ?? ["reply": payload]
                if result["ok"] as? Bool == false {
                    throw BrowserBridgeError.scriptError(result["note"] as? String ?? "It did not happen.")
                }
                if result.count > 2 || result["ok"] == nil { results.append(result.filter { $0.key != "ok" }) }
            } catch AgentDispatchError.sessionStopped {
                throw AgentDispatchError.sessionStopped
            } catch {
                return OhmJSON.string([
                    "ok": false, "results": results,
                    "failed":
                        "Step \(index + 1) of \(steps.count), \(step.action.rawValue): \(error.localizedDescription) The steps after it did not run.",
                ])
            }
        }
        let reply: [String: Any] = results.isEmpty ? ["ok": true] : ["ok": true, "results": results]
        return OhmJSON.string(reply)
    }

    private func saveComputerScreenshot(_ payload: String) throws -> String {
        guard var result = OhmJSON.parseObject(payload),
            let image = OhmJSON.extractScreenshotImage(from: &result),
            let data = Data(base64Encoded: image.base64)
        else {
            return payload
        }
        let jail = ArtifactJail(rootDirectory: artifactsDirectory)
        let url = try jail.resolveURL(
            for: "computer/\(UUID().uuidString).\(image.fileExtension)", createRootIfNeeded: true)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        result["path"] = url.path
        result["byteCount"] = data.count
        result["mimeType"] = image.mimeType
        return OhmJSON.string(result)
    }

    // MARK: - Script-Owned Tabs & Resources

    /// Closes every copy a turn opened, as it ends however it ends.
    public func closeHiddenCopies() async {
        copyGeneration += 1
        guard let bridge else { return }
        for id in hiddenCopyIDs {
            _ = await bridge.closeTab(id: id)
            forgetClosedTab(id)
        }
    }

    func waitForTabReady(_ id: UUID, timeoutMs: Int = 10_000) async {
        await bridge?.waitForNavigationSettle(tabID: id, timeoutMs: timeoutMs)
    }

    func closeOwnedTabs(_ ids: Set<UUID>) async {
        guard let bridge, !ids.isEmpty, !drivingSession.humanDriving else { return }
        for id in ids {
            _ = await bridge.closeTab(id: id)
            forgetClosedTab(id)
        }
    }

    private func forgetClosedTab(_ tabID: UUID) {
        attachedTabIDs.remove(tabID)
        hiddenCopyIDs.remove(tabID)
        if attachedTabID == tabID { attachedTabID = attachedTabIDs.first }
        if pickedTabID == tabID { pickedTabID = nil }
        latestRefsByTabID.removeValue(forKey: tabID)
        latestGenerationByTabID.removeValue(forKey: tabID)
        latestTreeByTabID.removeValue(forKey: tabID)
        invalidatePendingGrantsOnMutation()
    }

    public func readResource(uri: String, context: AgentPolicyContext = AgentPolicyContext()) async throws
        -> AgentResourceContent
    {
        let json = "application/json"
        if uri == "ohm://tabs" || uri == "ohm://spaces" {
            guard !context.isPrivateSpace, let bridge else {
                return AgentResourceContent(uri: uri, mimeType: json, text: "[]")
            }
            let text =
                uri == "ohm://tabs"
                ? try encodeCodable(await bridge.listTabs(includePrivate: false).filter { !$0.isPrivate })
                : try encodeCodable(await bridge.listSpaces())
            return AgentResourceContent(uri: uri, mimeType: json, text: text)
        }
        if let tabID = Self.tabID(inResourceURI: uri) {
            try requireNonPrivate(context)
            let bridge = try requireBridge()
            let authorized = try await resolveAndAuthorizeTabID(from: ["tabID": tabID.uuidString], bridge: bridge)
            let page = try await bridge.readPage(tabID: authorized)
            try await refuseTakenOut(authorized)
            await recordPageRead(page, in: authorized)
            let text = (["# \(page.title)", page.url] + page.paragraphs).joined(separator: "\n\n")
            return AgentResourceContent(uri: uri, mimeType: "text/markdown", text: text)
        }
        throw AgentDispatchError.invalidArguments("Unknown resource: \(uri)")
    }

    public static func tabID(inResourceURI uri: String) -> UUID? {
        let parts = uri.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 5, parts[0] == "ohm:", parts[2] == "tab", parts[4] == "text" else { return nil }
        return UUID(uuidString: String(parts[3]))
    }

    // MARK: - Policy Gates

    private func configureScopeTaintGate(context: AgentPolicyContext) async {
        let nonPrivateTabs = if let bridge { await visibleTabs(on: bridge) } else { [AgentTabSummary]() }
        let scopedTabs: [AgentTabSummary]
        if context.isPrivateSpace {
            scopedTabs = []
        } else if !attachedTabIDs.isEmpty {
            scopedTabs = nonPrivateTabs.filter { attachedTabIDs.contains($0.id) }
        } else if let attachedTabID, let tab = nonPrivateTabs.first(where: { $0.id == attachedTabID }) {
            scopedTabs = [tab]
        } else if let bridge, let activeID = await bridge.activeTabID(),
            let activeTab = nonPrivateTabs.first(where: { $0.id == activeID })
        {
            scopedTabs = [activeTab]
        } else if let firstActive = nonPrivateTabs.first(where: \.isActive) {
            scopedTabs = [firstActive]
        } else {
            scopedTabs = []
        }
        scopeTaintGate.configure(
            attachedTabs: context.isPrivateSpace ? 0 : scopedTabs.count, isPrivate: context.isPrivateSpace)
        if inScopeOrigins.isEmpty && !context.isPrivateSpace {
            for tab in scopedTabs {
                if let url = URL(string: tab.urlString), let origin = Self.canonicalOrigin(for: url) {
                    inScopeOrigins.insert(origin)
                }
            }
        }
    }

    private func enforcePrivateSpaceReadGate(for toolName: String, context: AgentPolicyContext) throws {
        let pageReadTools: Set<String> = [
            "browser_search", "browser_fetch", "browser_snapshot", "browser_read", "browser_transcript", "browser_copy",
            "browser_evaluate", "browser_screenshot", "browser_console", "browser_network",
        ]
        if context.isPrivateSpace && pageReadTools.contains(toolName) && scopeTaintGate.readGrants == 0 {
            throw AgentDispatchError.privateSpaceReadBlocked
        }
        if context.isPrivateSpace && AgentToolCatalog.workspaceToolNames.contains(toolName) {
            throw AgentDispatchError.privateSpaceReadBlocked
        }
    }

    private func enforceComputerUseGate(for toolName: String, context: AgentPolicyContext) throws {
        guard toolName == "computer" else { return }
        try requireNonPrivate(context)
        guard context.computerUseEnabled else {
            throw AgentDispatchError.computerUseBlocked("Computer use is off. Enable it in Ohm Settings.")
        }
    }

    private func enforceDrivingSession(for toolName: String, context: AgentPolicyContext) async throws {
        let mutatingTools: Set<String> = [
            "browser_act", "browser_batch", "browser_menu", "browser_open", "browser_copy", "browser_show",
            "browser_close", "browser_focus", "browser_navigate", Self.scriptEvaluationGate, Self.computerControlGate,
        ]
        guard mutatingTools.contains(toolName) else { return }
        if drivingSession.humanDriving { throw AgentDispatchError.humanDriving }
        if !drivingSession.sessionActive {
            guard context.autoStartDriving && drivingSession.stopGeneration == 0 else {
                throw AgentDispatchError.sessionStopped
            }
            let needsNoTab =
                toolName == "browser_open" || toolName == "browser_copy" || toolName == Self.computerControlGate
            let tabCount: Int
            if let bridge {
                let tabs = await visibleTabs(on: bridge)
                let scoped =
                    attachedTabIDs.isEmpty ? min(1, tabs.count) : tabs.filter { attachedTabIDs.contains($0.id) }.count
                tabCount = needsNoTab ? max(1, scoped) : scoped
            } else {
                tabCount =
                    needsNoTab ? 1 : (!attachedTabIDs.isEmpty ? attachedTabIDs.count : (attachedTabID == nil ? 0 : 1))
            }
            drivingSession.start(attachedTabs: tabCount)
            drivingSessionGeneration &+= 1
        }
        if !drivingSession.agentCanDispatch {
            if drivingSession.humanDriving { throw AgentDispatchError.humanDriving }
            throw AgentDispatchError.sessionStopped
        }
    }

    private func enforceTrustDial(toolName: String, mode: TrustDialMode) throws {
        guard mode == .look else { return }
        let readOnlyTools: Set<String> = [
            "browser_tabs", "browser_search", "browser_fetch", "browser_snapshot", "browser_read", "browser_transcript",
            "browser_screenshot", "browser_spaces", "browser_menu", "browser_repl", "browser_console",
            "browser_network", "memory_recall", "memory_search", "memory_read",
            "workspace_locate", "workspace_list", "workspace_read",
            "orchestrator_capabilities", "delegate_task", "task_status", "thread_list", "thread_read",
            "device_list", "tool_search", "tool_call",
        ]
        if !readOnlyTools.contains(toolName) {
            throw AgentDispatchError.deniedByTrustDial(mode: mode, tool: toolName)
        }
    }

    private func requireHighImpactGrant(
        _ request: AgentApprovalRequest, tabID: UUID?, ref: String?, context: AgentPolicyContext
    ) async throws {
        dispatchGrantGate.issueGrant(bindingValid: isBindingValid(tabID: tabID, ref: ref))
        let isAnswered: Bool
        do {
            isAnswered = try await authorize(request, asksAlways: true, context: context)
        } catch {
            dispatchGrantGate.expire()
            throw error
        }
        // The grant holds the person's answer to the page they saw. Where nobody was asked there is none to hold.
        guard isAnswered else {
            dispatchGrantGate.expire()
            return
        }
        if drivingSession.humanDriving {
            dispatchGrantGate.revokeByStop()
            throw AgentDispatchError.humanDriving
        }
        guard dispatchGrantGate.attemptDispatch() else { throw AgentDispatchError.dispatchGrantInvalidated }
        _ = dispatchGrantGate.attemptDispatch()
    }

    private func isBindingValid(tabID: UUID?, ref: String?) -> Bool {
        guard let tabID, let ref, let refs = latestRefsByTabID[tabID], !refs.isEmpty else { return true }
        return refs.contains { Self.refMatches($0, target: ref) }
    }

    /// Whether the person attached, named, or in this turn allowed `origin`, or the turn reached it before it read a
    /// signed-in page.
    private func isInScope(_ origin: String) -> Bool {
        if inScopeOrigins.contains(origin) || approvedOrigins.contains(origin) { return true }
        let host = URL(string: origin)?.host?.lowercased() ?? origin
        return namedHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    private func opensNewSite(_ origin: String?) -> Bool {
        guard scopeTaintGate.readUntrusted, scopeTaintGate.readCredentialed else { return false }
        return origin.map { !isInScope($0) } ?? true
    }

    /// Where a fetch may be redirected: anywhere until the turn read a signed-in page, or in Full Access.
    private func redirectOrigins(context: AgentPolicyContext) async -> Set<String>? {
        guard scopeTaintGate.readCredentialed, !(await context.currentPermissions().hasFullAccess) else { return nil }
        return inScopeOrigins.union(approvedOrigins)
    }

    func authorizeOutboundSearch(_ queries: [String], context: AgentPolicyContext) async throws {
        let query = queries.joined(separator: " · ")
        let isNew = opensNewSite("search")
        let carried = signedInTextCarried(by: queries, to: nil, target: "search")
        guard isNew || carried != nil else { return }
        try await authorizeSending(
            AgentApprovalRequest(
                toolName: "browser_search", domain: String(localized: "Web search"),
                actionSummary: "Search the web for “\(query.prefix(160))”", reversibility: .irreversible, detail: query,
                targetOrigin: "search", kind: .navigate, opensNewSite: isNew, signedInTextSource: carried?.site,
                reason: carried?.reason(to: "a search engine")
                    ?? "Ask read \(privateSource), and a search sends its words to a search engine."),
            target: "search", context: context)
    }

    private func authorizeOutboundURL(_ url: URL, toolName: String, context: AgentPolicyContext) async throws {
        let targetOrigin = Self.canonicalOrigin(for: url) ?? url.absoluteString.lowercased()
        let isNew = opensNewSite(targetOrigin)
        let carried = signedInTextCarried(by: [url.absoluteString], to: targetOrigin, target: targetOrigin)
        guard isNew || carried != nil else { return }
        let host = url.host ?? targetOrigin
        try await authorizeSending(
            AgentApprovalRequest(
                toolName: toolName, domain: url.absoluteString, actionSummary: "Open \(host)",
                reversibility: .irreversible, detail: url.absoluteString, targetOrigin: targetOrigin, kind: .navigate,
                opensNewSite: isNew, signedInTextSource: carried?.site, reason: carried?.reason(to: host)),
            target: targetOrigin, context: context)
    }

    /// Asks for a request that leaves the turn's scope, and holds it to `ScopeTaintGate`. An approval covers this
    /// origin, and the signed-in site whose text it sends, until the turn ends.
    private func authorizeSending(_ request: AgentApprovalRequest, target: String, context: AgentPolicyContext)
        async throws
    {
        let approved = try await authorize(request, asksAlways: true, context: context)
        let permissions = await context.currentPermissions()
        scopeTaintGate.requestOutOfScopeEgress(
            approved: approved, hasFullAccess: permissions.hasFullAccess, asksNothing: permissions.asksNothing,
            carriesSignedInText: request.signedInTextSource != nil)
        guard scopeTaintGate.egressAllowed else { throw AgentDispatchError.declinedByPerson(request) }
        guard approved else { return }
        approvedOrigins.insert(target)
        if let source = request.signedInTextSource {
            approvedTextRoutes.insert(TextRoute(source: source, target: target))
        }
    }

    /// What the turn read that is the person's own, as they know it.
    private var privateSource: String {
        credentialedOrigins.last.map { "a page you're signed in to on \(URL(string: $0)?.host ?? $0)" } ?? privateRead
            ?? "something private"
    }

    private struct CarriedText {
        let site: String
        let excerpt: String

        func reason(to target: String) -> String {
            site.hasPrefix(SignedInTextLedger.filePrefix)
                ? "It would send “\(excerpt.prefix(80))” from \(site.dropFirst(SignedInTextLedger.filePrefix.count)) on this Mac to \(target)."
                : "It would send “\(excerpt.prefix(80))” from your signed-in page on \(site) to \(target)."
        }
    }

    /// The signed-in text that `texts` would take to `origin`, unless the person allowed that in this turn.
    private func signedInTextCarried(by texts: [String], to origin: String?, target: String) -> CarriedText? {
        for text in texts {
            guard let carried = signedInText.text(carriedBy: text, to: origin),
                !approvedTextRoutes.contains(TextRoute(source: carried.site, target: target))
            else { continue }
            return CarriedText(site: carried.site, excerpt: carried.excerpt)
        }
        return nil
    }

    /// The page `raw` names: an address of the web, with or without its scheme, a file on this Mac, or a blank page.
    static func address(_ raw: String?) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if raw.hasPrefix("/") || raw.hasPrefix("~") {
            let file = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath)
            return FileManager.default.fileExists(atPath: file.path) ? file : nil
        }
        guard let url = URL(string: raw) else { return nil }
        switch url.scheme?.lowercased() {
        case "http", "https", "file": return url
        case "about": return raw == "about:blank" ? url : nil
        case nil: return raw.contains(".") ? URL(string: "https://" + raw) : nil
        // `localhost:3000` reads as a scheme.
        default:
            return url.host == nil && Int(url.path.isEmpty ? "" : String(url.path.prefix { $0 != "/" })) != nil
                ? URL(string: "http://" + raw) : nil
        }
    }

    private func authorizeOpening(_ url: URL, toolName: String, context: AgentPolicyContext) async throws {
        if url.isFileURL {
            // What a file on this Mac holds is as private as a signed-in page.
            try await authorize(
                AgentApprovalRequest(
                    toolName: toolName, domain: "", actionSummary: "Open \(url.lastPathComponent) from this Mac",
                    reversibility: .ohmCanUndo, detail: url.path, kind: .submit),
                asksAlways: true, context: context)
            markPrivate("\(url.lastPathComponent) on this Mac")
            return try await checkStillAllowed(toolName, context: context)
        }
        try await authorizeOutboundURL(url, toolName: toolName, context: context)
        let pays = AgentPaymentCheck.pays(opening: url)
        if pays || Self.isSensitiveURL(url) {
            try await requireHighImpactGrant(
                AgentApprovalRequest(
                    toolName: toolName, domain: url.host ?? "",
                    actionSummary: Self.humanSensitiveURLApprovalTitle(for: url),
                    reversibility: pays ? .irreversible : .ohmCanUndo, detail: url.absoluteString,
                    targetOrigin: Self.strictCanonicalOrigin(for: url), kind: pays ? .pay : nil),
                tabID: nil, ref: nil, context: context)
        }
        try await checkStillAllowed(toolName, context: context)
    }

    /// Asked right before a step changes something: the checks before it may have waited, for a page or for the person,
    /// while the turn was stopped, taken over or made Read only.
    private func checkStillAllowed(_ toolName: String, context: AgentPolicyContext) async throws {
        try enforceTrustDial(toolName: toolName, mode: await context.currentPermissions().mode)
        try Task.checkCancellation()
        if drivingSession.humanDriving { throw AgentDispatchError.humanDriving }
    }

    /// The web addresses written out in `words`, such as `play.google.com` or a pasted one.
    private static func addresses(in words: String) -> [URL] {
        guard let links = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        return links.matches(in: words, range: NSRange(words.startIndex..., in: words)).compactMap(\.url).filter {
            ["http", "https"].contains($0.scheme?.lowercased())
        }
    }

    static func hosts(namedIn words: String) -> Set<String> {
        Set(
            addresses(in: words).compactMap { url in
                guard let host = url.host?.lowercased(), host.contains(".") else { return nil }
                return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            })
    }

    private func authorizeScriptEvaluation(
        _ expression: String, tabID: UUID, tabURL: String, bridge: any OhmBrowserBridge, context: AgentPolicyContext
    ) async throws {
        guard !context.isPrivateSpace else { throw AgentDispatchError.privateSpaceReadBlocked }
        try await enforceDrivingSession(for: Self.scriptEvaluationGate, context: context)
        let url = URL(string: tabURL)
        let host = url?.host ?? ""
        let site = host.isEmpty ? "this page" : host
        let origin = Self.strictCanonicalOrigin(forURLString: tabURL)
        let check = await paymentCheck(tabID: tabID, tabURL: tabURL, bridge: bridge)
        let pays = check?.pays(running: expression) == true
        var carried = signedInTextCarried(by: [expression], to: origin, target: origin ?? site)
        var reason = carried?.reason(to: site)
        // A script can read the page and send it anywhere, so one that sends counts as carrying the page's text.
        if carried == nil, scopeTaintGate.readCredentialed, Self.sendsFromScript(expression, on: host) {
            carried = CarriedText(site: site, excerpt: "")
            reason = "The script can send what it reads on \(site) to another site."
        }
        guard pays || carried != nil || !Self.isLocalDevelopmentURL(url) else { return }
        try await authorize(
            AgentApprovalRequest(
                toolName: "browser_evaluate", domain: host, actionSummary: "Run custom JavaScript on \(site)",
                reversibility: .siteCanUndo, tabID: tabID, detail: expression, targetOrigin: origin,
                kind: pays ? .pay : .submit, signedInTextSource: carried?.site, reason: reason),
            asksAlways: true, context: context)
    }

    /// Whether a script names another site and a way to send there, or hides what it does. A page's own requests, and
    private static let scriptAddressRegex = try? NSRegularExpression(
        pattern: #"(?:https?:|wss?:|["'`])//([a-z0-9.\-]+)"#)

    /// scripts that only read, don't count.
    static func sendsFromScript(_ expression: String, on host: String) -> Bool {
        let lower = expression.lowercased()
        let sends = [
            "fetch", "xmlhttprequest", "sendbeacon", "websocket", "eventsource", "import(", "src", "location", "open(",
            "href", "submit", "postmessage", "rtcpeer", "action",
        ].contains { lower.contains($0) }
        guard sends else { return false }
        if ["eval(", "atob(", "fromcharcode", "new function("].contains(where: { lower.contains($0) }) { return true }
        let site = PublicSuffix.etldPlusOne(for: host)
        guard let address = scriptAddressRegex else { return true }
        return address.matches(in: lower, range: NSRange(lower.startIndex..., in: lower)).contains { match in
            Range(match.range(at: 1), in: lower).map { PublicSuffix.etldPlusOne(for: String(lower[$0])) != site }
                ?? true
        }
    }

    /// Lets `request` through, asks the person about it, or refuses it, as their permission mode says. Answers whether
    /// the person approved it. Draft changes ask only when `asksAlways`.
    @discardableResult
    private func authorize(_ request: AgentApprovalRequest, asksAlways: Bool, context: AgentPolicyContext)
        async throws -> Bool
    {
        var effectiveTaint = scopeTaintGate
        if context.isPrivateSpace && !effectiveTaint.isPrivateSpace {
            effectiveTaint.configure(attachedTabs: 0, isPrivate: true)
        }
        let candidateSource =
            effectiveTaint.readCredentialed
            ? credentialedSourceOrigin(forTargetOrigin: request.targetOrigin) : lastReadOrigin
        let sourceOrigin = candidateSource.flatMap { Self.strictCanonicalOrigin(forURLString: $0) }
        let permissions = await context.currentPermissions()
        let decision = ActionBlastRadiusGate.evaluate(
            action: request.proposedAction, taint: effectiveTaint, sourceOrigin: sourceOrigin ?? "",
            permissions: permissions)
        let gateReason: String?
        switch decision.disposition {
        case .blockTainted(let reason):
            throw AgentDispatchError.blockedByPolicy(reason)
        case .allowSilently where request.proposedAction.kind == .pay:
            await context.onUnaskedPayment?(request)
            return false
        case .allowSilently where !asksAlways || permissions.hasFullAccess:
            return false
        case .stageForDryRunCommit where !asksAlways:
            return false
        case .requireExplicitApproval(let reason):
            gateReason =
                request.opensNewSite && sourceOrigin == nil
                ? "Ask read \(privateRead ?? "something private"), and you haven't named \(request.domain.isEmpty ? "this site" : request.domain)."
                : request.opensNewSite || request.kind == .pay ? reason : nil
        case .allowSilently, .stageForDryRunCommit:
            gateReason = nil
        }
        let enriched = request.withScopeContext(
            taint: effectiveTaint, sourceOrigin: sourceOrigin, reason: request.reason ?? gateReason)
        guard let handler = context.approvalHandler else { throw AgentDispatchError.approvalRequired(enriched) }
        if !(await waitingForPerson { await handler(enriched) }) { throw AgentDispatchError.declinedByPerson(enriched) }
        return true
    }

    /// What the page in `tabID` shows now, for telling a payment from any other press. Falls back to the last snapshot
    /// when the page doesn't answer.
    private func paymentCheck(tabID: UUID, tabURL: String, bridge: any OhmBrowserBridge) async -> AgentPaymentCheck? {
        struct Page: Decodable {
            let title: String
            let text: String
            let hasCardFields: Bool
        }
        if let raw = try? await bridge.evaluateReadOnly(tabID: tabID, expression: Self.paymentPageQuery),
            let page = try? Self.jsonDecoder.decode(Page.self, from: Data(raw.utf8))
        {
            return AgentPaymentCheck(url: tabURL, title: page.title, text: page.text, hasCardFields: page.hasCardFields)
        }
        guard let tree = latestTreeByTabID[tabID] else { return nil }
        let names = (latestRefsByTabID[tabID] ?? []).map { $0.name.lowercased() }
        return AgentPaymentCheck(
            url: tabURL, title: "", text: tree,
            hasCardFields: names.contains { $0.contains("card number") || $0.contains("cvc") || $0.contains("cvv") })
    }

    // MARK: - Signing In

    /// `output` of a page, with how Ohm could sign in there while nobody is.
    private func sayingSignIn(_ output: [String: Any], tabID: UUID, bridge: any OhmBrowserBridge) async -> String {
        var output = output
        output["signIn"] = await bridge.signInHint(tabID: tabID)
        return OhmJSON.string(output)
    }

    /// Signs the tab in, asking the person for saved sign-in permission and for human-only steps
    /// (2FA codes, CAPTCHAs, consent, manual sign-in). If the person taps Done while the page still
    /// waits for the same step, re-asks cleanly up to a bounded retry count instead of bailing out.
    private func signIn(tabID: UUID, account: String?, bridge: any OhmBrowserBridge, context: AgentPolicyContext)
        async throws -> String
    {
        var turn = SignInTurn.begin(account: account)
        var attemptsByNeed: [SignInNeed: Int] = [:]
        var totalPersonWaits = 0
        let maxAttemptsPerNeed = 4
        let maxTotalPersonWaits = 8
        while true {
            let outcome = try await bridge.signIn(tabID: tabID, turn)
            invalidatePendingGrantsOnMutation()
            let url = await resolveTabURLString(tabID: tabID, bridge: bridge)
            var answer: [String: Any] = ["tabID": tabID.uuidString, "url": url]
            switch outcome {
            case .signedIn(let way):
                markCredentialed(origin: Self.strictCanonicalOrigin(forURLString: url))
                if let way {
                    answer["with"] = way.method
                    answer["account"] = way.account
                    let site = URL(string: url)?.host ?? ""
                    await context.onVaultUsed?(
                        VaultUse(kind: .signIn(method: way.method), site: site, account: way.account))
                }
                answer["signedIn"] = true
                return OhmJSON.string(answer)
            case .asksFirst(let id, let way, let site):
                // A folder in Full Access says nothing about saved sign-ins while this Mac isn't in it.
                let isAllowed = try await authorize(
                    AgentApprovalRequest(
                        toolName: "browser_sign_in", domain: site, actionSummary: way.request(to: site),
                        reversibility: .siteCanUndo, tabID: tabID, targetOrigin: "https://\(site)", kind: .fill,
                        needsOwnYes: await context.currentPermissions().hasFullAccess),
                    asksAlways: true, context: context)
                guard isAllowed else { throw OhmVaultError.deniedByPolicy(.never) }
                turn = .allowed(id)
            case .needsPerson(let need)
            where (attemptsByNeed[need, default: 0] < maxAttemptsPerNeed) && (totalPersonWaits < maxTotalPersonWaits):
                attemptsByNeed[need, default: 0] += 1
                totalPersonWaits += 1
                try await wait(for: need, tabID: tabID, site: url, bridge: bridge, context: context)
                turn = .personDone
            case .needsPerson(let need):
                answer["signedIn"] = false
                answer["needs"] = need.request
                return OhmJSON.string(answer)
            }
        }
    }

    /// Asks the person for what only they can do on the page, and goes on by itself once they have, or once they say
    /// so. It allows nothing: what comes after passes every check as before.
    private func wait(
        for need: SignInNeed, tabID: UUID, site: String, bridge: any OhmBrowserBridge, context: AgentPolicyContext
    ) async throws {
        let request = AgentApprovalRequest(
            toolName: Self.signInTool, domain: URL(string: site)?.host ?? "", actionSummary: need.request,
            reversibility: .ohmCanUndo, tabID: tabID, targetOrigin: Self.strictCanonicalOrigin(forURLString: site),
            reason: "Ask carries on automatically once you’re done.", signInNeed: need)
        guard let handler = context.approvalHandler else { throw AgentDispatchError.approvalRequired(request) }
        let answered = await waitingForPerson {
            await withTaskGroup(of: Bool.self) { group in
                group.addTask { await handler(request) }
                group.addTask { await Self.notices(need, isMetIn: tabID, bridge: bridge) }
                let first = await group.next() ?? false
                group.cancelAll()
                return first
            }
        }
        try Task.checkCancellation()
        guard answered else { throw AgentDispatchError.declinedByPerson(request) }
    }

    /// True once the page has stopped waiting for two looks in a row, so a redirect on the way doesn't count. False
    /// when the wait ends first.
    private static func notices(_ need: SignInNeed, isMetIn tabID: UUID, bridge: any OhmBrowserBridge) async -> Bool {
        var isMet = false
        while !Task.isCancelled {
            try? await Task.sleep(for: signInPollInterval)
            let waits = await bridge.isWaiting(for: need, tabID: tabID) ?? true
            if !waits, isMet, !Task.isCancelled { return true }
            isMet = !waits
        }
        return false
    }

    // MARK: - Snapshots & Actions Helpers

    /// Reads and compacts a short excerpt of `tabID` for Turn-1 prompt context while preserving
    /// Private Space, locked Space, credentialed-content, and taint-tracking guarantees.
    /// Returns `nil` when the tab is disallowed, credentialed, empty, or does not respond within `timeout`.
    public func prefetchPageContext(
        tabID: UUID, maxChars: Int = 4000, context: AgentPolicyContext = AgentPolicyContext(),
        timeout: Duration = .milliseconds(1200)
    ) async -> PrefetchedPageExcerpt? {
        guard !context.isPrivateSpace, !scopeTaintGate.isPrivateSpace, !Task.isCancelled, let bridge else {
            return nil
        }
        let nonPrivateTabs = await visibleTabs(on: bridge)
        guard let tab = nonPrivateTabs.first(where: { $0.id == tabID }),
            attachedTabIDs.isEmpty || attachedTabIDs.contains(tabID),
            let scheme = URL(string: tab.urlString)?.scheme?.lowercased(), scheme == "http" || scheme == "https"
        else {
            return nil
        }
        guard let page = await Self.readPageWithTimeout(bridge: bridge, tabID: tabID, timeout: timeout),
            !Task.isCancelled
        else {
            return nil
        }
        if !page.url.isEmpty,
            let pageScheme = URL(string: page.url)?.scheme?.lowercased(),
            pageScheme != "http" && pageScheme != "https"
        {
            return nil
        }
        let resolvedURL = page.url.isEmpty ? tab.urlString : page.url
        let resolvedTitle = page.title.isEmpty ? tab.title : page.title
        // What a signed-in page says stays out of the prompt until the agent asks for it.
        guard let excerpt = Self.compactPageExcerpt(page.paragraphs, maxChars: maxChars),
            await !showsSignIn(page, in: tabID)
        else { return nil }
        await recordPageRead(page, in: tabID)
        return PrefetchedPageExcerpt(title: resolvedTitle, url: resolvedURL, excerpt: excerpt)
    }

    private func captureAndRecordSnapshot(
        tabID: UUID, interactiveOnly: Bool = true, showHidden: Bool = false,
        selector: String? = nil, rootRef: String? = nil, bridge: any OhmBrowserBridge, context: AgentPolicyContext
    ) async throws -> AgentSnapshotResult {
        let snap = try await bridge.snapshot(
            tabID: tabID, interactiveOnly: interactiveOnly, showHidden: showHidden,
            selector: selector, rootRef: rootRef)
        await recordSnapshot(snap, tabID: tabID, rootRef: rootRef, context: context)
        outlinedTabID = tabID
        return snap
    }

    private func recordSnapshot(_ snap: AgentSnapshotResult, tabID: UUID, rootRef: String?, context: AgentPolicyContext)
        async
    {
        let snapOrigin = Self.strictCanonicalOrigin(forURLString: snap.url)
        recordReadOrigin(snapOrigin)
        let isShown = SignedInSigns.areShown(
            in: snap.tree, controls: snap.refs.map(\.name), addresses: snap.refs.compactMap(\.href),
            hasFilledSecret: snap.refs.contains { $0.isSensitive && $0.value != nil })
        recordText(
            snap.tree, url: snap.url, isSignedIn: isShown ? true : await offersSignOut(in: tabID),
            links: snap.refs.compactMap(\.href))
        let prevGen = latestGenerationByTabID[tabID]
        if prevGen == nil || snap.generation >= (prevGen ?? .min) {
            if let prevGen, prevGen != snap.generation { invalidatePendingGrantsOnMutation() }
            latestGenerationByTabID[tabID] = snap.generation
            latestTreeByTabID[tabID] = snap.tree
            if rootRef != nil, prevGen == snap.generation, let known = latestRefsByTabID[tabID] {
                let scoped = Set(snap.refs.map(\.raw))
                latestRefsByTabID[tabID] = known.filter { !scoped.contains($0.raw) } + snap.refs
            } else {
                latestRefsByTabID[tabID] = snap.refs
            }
        }
        if !context.isPrivateSpace, !scopeTaintGate.readCredentialed, let snapURL = URL(string: snap.url),
            let origin = Self.canonicalOrigin(for: snapURL)
        {
            inScopeOrigins.insert(origin)
        }
    }

    private func openTab(
        rawURL: String?, background: Bool, returnSnapshot: Bool, returnRead: Bool = false,
        bridge: any OhmBrowserBridge, context: AgentPolicyContext
    ) async throws -> String {
        guard let url = Self.address(rawURL) else {
            throw AgentDispatchError.invalidArguments("browser_open needs a web address or a file's path")
        }
        let targetOrigin = Self.canonicalOrigin(for: url) ?? url.absoluteString.lowercased()
        try await authorizeOpening(url, toolName: "browser_open", context: context)
        let tab =
            background
            ? try await bridge.openBackgroundTab(url: url) : try await bridge.openTab(url: url, background: false)
        attachedTabIDs.insert(tab.id)
        if !background || attachedTabID == nil {
            attachedTabID = tab.id
            usedTab = (tab.id, true)
        }
        if !context.isPrivateSpace, !scopeTaintGate.readCredentialed { inScopeOrigins.insert(targetOrigin) }
        invalidatePendingGrantsOnMutation()
        return try await describeOpened(
            tab, returnSnapshot: returnSnapshot, returnRead: returnRead, bridge: bridge, context: context)
    }

    /// `tab` as its opener reads it, with its outline or text when asked for.
    private func describeOpened(
        _ tab: AgentTabSummary, returnSnapshot: Bool, returnRead: Bool, bridge: any OhmBrowserBridge,
        context: AgentPolicyContext
    ) async throws -> String {
        guard returnSnapshot || returnRead, !context.isPrivateSpace else { return try encodeCodable(tab) }
        var dict = OhmJSON.object(tab) as? [String: Any] ?? [:]
        if returnSnapshot,
            let snap = try? await captureAndRecordSnapshot(tabID: tab.id, bridge: bridge, context: context)
        {
            if !snap.title.isEmpty { dict["title"] = snap.title }
            dict["tree"] = Self.compactSnapshotTree(snap.tree, maxChars: 4000)
            if !snap.diff.isEmpty { dict["diff"] = snap.diff }
            dict["generation"] = snap.generation
            dict["refsCount"] = snap.refsCount
            dict["url"] = snap.url
        }
        if returnRead, let readResult = try? await bridge.readPage(tabID: tab.id) {
            await recordPageRead(readResult, in: tab.id)
            if !readResult.title.isEmpty { dict["title"] = readResult.title }
            dict["paragraphs"] = readResult.paragraphs
            if !readResult.links.isEmpty {
                dict["links"] = readResult.links.map { ["text": $0.text, "url": $0.url] }
            }
        }
        return await sayingSignIn(dict, tabID: tab.id, bridge: bridge)
    }

    private func resolveActionText(
        rawAction: String, args: [String: Any], tabID: UUID, bridge: any OhmBrowserBridge, context: AgentPolicyContext
    ) async throws -> String? {
        let text = args["text"] as? String
        guard rawAction.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "upload" else { return text }
        guard !context.isPrivateSpace else { throw AgentDispatchError.privateSpaceReadBlocked }
        let jail = ArtifactJail(rootDirectory: artifactsDirectory)
        var files: [URL] = []
        for raw in (args["paths"] as? [String] ?? []) + [args["path"] as? String].compactMap({ $0 }) where !raw.isEmpty
        {
            let file =
                (try? jail.resolveURL(for: raw, createRootIfNeeded: false))
                .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
                ?? URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).resolvingSymlinksInPath()
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                throw AgentDispatchError.invalidArguments("No file at '\(raw)'")
            }
            files.append(file)
        }
        let own = files.filter { !$0.path.hasPrefix(jail.canonicalRootPath + "/") }
        if !own.isEmpty {
            let tabURL = await resolveTabURLString(tabID: tabID, bridge: bridge)
            let domain = URL(string: tabURL)?.host ?? ""
            try await authorize(
                AgentApprovalRequest(
                    toolName: "browser_act", domain: domain,
                    actionSummary:
                        "Upload \(own.map(\.lastPathComponent).joined(separator: ", ")) to \(domain.isEmpty ? "this page" : domain)",
                    reversibility: .irreversible, tabID: tabID, detail: own.map(\.path).joined(separator: "\n"),
                    targetOrigin: Self.strictCanonicalOrigin(forURLString: tabURL), kind: .send),
                asksAlways: true, context: context)
        }
        if files.isEmpty {
            // What the agent wrote itself goes as a file too.
            let name = (args["fileName"] as? String).flatMap { $0.isEmpty ? nil : ($0 as NSString).lastPathComponent }
            let bytes = (args["contentBase64"] as? String).flatMap {
                Data(base64Encoded: $0, options: .ignoreUnknownCharacters)
            }
            guard let content = bytes ?? text.map({ Data($0.utf8) }) else {
                throw AgentDispatchError.invalidArguments("upload needs `paths`, or `fileName` with `text`")
            }
            let file = try jail.resolveURL(
                for: "uploads/\(UUID().uuidString)/\(name ?? "document.txt")", createRootIfNeeded: true)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: file, options: .atomic)
            files = [file]
        }
        return OhmJSON.string(["paths": files.map(\.path)])
    }

    private static let supportedActVerbs: Set<String> = [
        "click", "doubleclick", "rightclick", "drag", "type", "press", "select", "hover", "focus", "scroll", "upload",
    ]

    private func performValidatedAction(
        toolName: String, tabID: UUID, ref: String, rawAction: String, text: String?,
        clearFirstOverride: Bool?, place: AgentActPlace = AgentActPlace(), bridge: any OhmBrowserBridge,
        context: AgentPolicyContext
    ) async throws -> AgentActResult {
        let trimmed = rawAction.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let action = trimmed == "fill" ? "type" : trimmed
        guard Self.supportedActVerbs.contains(action) else {
            throw AgentDispatchError.invalidArguments(
                "Unsupported action '\(rawAction)'. Expected click, doubleclick, rightclick, drag, fill, type, press, select, hover, focus, scroll, upload, accept or dismiss."
            )
        }
        let keys = action == "press" ? AgentPressedKeys(text) : nil
        if action == "press" {
            guard keys != nil else {
                throw AgentDispatchError.invalidArguments(
                    "press needs `text` with the keys, such as Enter or Shift+Tab. To press a button, use click.")
            }
        }
        let clearFirst = clearFirstOverride ?? (trimmed == "fill")
        let tabURL = await resolveTabURLString(tabID: tabID, bridge: bridge)
        let domain = URL(string: tabURL)?.host ?? ""
        func findRef(in refs: [PageRef]?) -> PageRef? {
            refs?.first(where: { $0.raw == ref }) ?? refs?.first(where: { Self.refMatches($0, target: ref) })
        }
        var matchedRef = findRef(in: latestRefsByTabID[tabID])
        // What was found at its place has a ref of its own, which another outline would end.
        // Match the default `interactiveOnly: true` snapshot first so CLI calls (`ohm snapshot` -> `ohm act`)
        // resolve the exact same refs; fall back to `interactiveOnly: false` only when not found there.
        if matchedRef == nil, place.found == nil {
            if let fresh = try? await bridge.snapshot(
                tabID: tabID, interactiveOnly: true, showHidden: false, selector: nil, rootRef: nil)
            {
                await recordSnapshot(fresh, tabID: tabID, rootRef: nil, context: context)
                matchedRef = findRef(in: latestRefsByTabID[tabID])
            }
            if matchedRef == nil,
                let full = try? await bridge.snapshot(
                    tabID: tabID, interactiveOnly: false, showHidden: false, selector: nil, rootRef: nil)
            {
                await recordSnapshot(full, tabID: tabID, rootRef: nil, context: context)
                matchedRef = findRef(in: latestRefsByTabID[tabID])
            }
        }
        // A ref just made for what is there owes nothing to an earlier outline.
        let expectedGeneration = place.found != nil ? nil : latestGenerationByTabID[tabID]
        let resolvedRef = matchedRef?.raw ?? ref
        let isClick = action == "click" || action == "doubleclick"
        let mutates = !["hover", "focus", "scroll", "rightclick"].contains(action)
        let actionRoles: Set<String> = ["button", "link", "menuitem", "option", "tab"]
        let buttonName =
            matchedRef.flatMap {
                $0.isSubmitLike || actionRoles.contains($0.role.lowercased()) ? $0.name : nil
            } ?? ""
        let targetName = (isClick || action == "press") ? (matchedRef?.name ?? "") : buttonName
        let isIrreversible = mutates && Self.grantsAccessOrDeletesAccount(targetName: buttonName)
        let activates = isClick || keys?.activates == true
        let isSubmit =
            mutates
            && (Self.isSubmitSendOrDelete(
                action: action, ref: resolvedRef, targetName: targetName, text: text,
                isLink: matchedRef?.role.lowercased() == "link")
                || matchedRef?.isSubmitLike == true
                // Nothing is known of a control the page doesn't list.
                || (activates && matchedRef == nil) || keys?.activatesAnotherControl == true
                || (keys?.sends == true && matchedRef.map(Self.sendsOnEnter) == true))
        // What goes into another site's frame goes to that site.
        let isForeign = matchedRef?.isInOtherSite == true
        let targetOrigin =
            isForeign ? matchedRef?.origin.lowercased() : Self.strictCanonicalOrigin(forURLString: tabURL)
        if mutates {
            // A link opens the address it names, like browser_navigate.
            let link = activates ? matchedRef?.href.flatMap(URL.init(string:)) : nil
            if let link, link.scheme?.hasPrefix("http") == true, opensNewSite(Self.canonicalOrigin(for: link)) {
                try await authorizeOutboundURL(link, toolName: toolName, context: context)
            }
            let control = matchedRef.map {
                AgentPaymentCheck.Control(name: $0.name, role: $0.role, isSubmit: $0.isSubmitLike)
            }
            var pays = false
            var amount: String?
            if isClick || ["press", "drag", "submit"].contains(action) {
                let check = await paymentCheck(tabID: tabID, tabURL: tabURL, bridge: bridge)
                pays =
                    (check ?? AgentPaymentCheck(url: tabURL, title: "", text: "", hasCardFields: false))
                    .pays(action: isClick || action == "drag" ? "click" : action, text: text, control: control)
                    || link.map(AgentPaymentCheck.pays(opening:)) == true
                amount = pays ? check?.amount : nil
            }
            // Signing in or signing up with one's own address is what the field is for.
            let isOwnAddress =
                Self.isAddress(text) && matchedRef.map { Self.takesAddress($0.name) } == true
            let carried =
                action == "upload" || isOwnAddress
                ? nil
                : signedInTextCarried(
                    // What is typed into a frame Ohm can't look in may go to any site.
                    by: [text ?? ""], to: place.found?.tag == "iframe" ? nil : targetOrigin,
                    target: targetOrigin ?? domain)
            let downloads = isClick && Self.downloads(matchedRef)
            let request = AgentApprovalRequest(
                toolName: toolName, domain: domain,
                actionSummary: pays
                    ? Self.paymentApprovalTitle(amount: amount, targetName: matchedRef?.name, domain: domain)
                    : downloads
                        ? "Download “\(matchedRef?.name ?? "")” from \(domain)"
                        : Self.humanActionApprovalTitle(
                            action: action, targetName: matchedRef?.name, domain: domain,
                            isIrreversible: isIrreversible),
                reversibility: pays || isIrreversible ? .irreversible : .siteCanUndo,
                tabID: tabID, ref: resolvedRef, detail: carried == nil ? nil : text, targetOrigin: targetOrigin,
                kind: pays ? .pay : downloads ? .download : isIrreversible || isSubmit ? .submit : .fill,
                opensNewSite: opensNewSite(targetOrigin), signedInTextSource: carried?.site,
                reason: carried?.reason(to: domain))
            if pays || isIrreversible || isSubmit || downloads {
                try await requireHighImpactGrant(request, tabID: tabID, ref: resolvedRef, context: context)
            } else if try await authorize(request, asksAlways: false, context: context) {
                if let targetOrigin { approvedOrigins.insert(targetOrigin) }
            }
            if let carried, let targetOrigin {
                approvedTextRoutes.insert(TextRoute(source: carried.site, target: targetOrigin))
            }
        }
        if matchedRef?.isSensitive == true {
            markCredentialed(origin: targetOrigin)
        }
        try await checkStillAllowed(toolName, context: context)
        try await refuseTakenOut(tabID)
        let result = try await bridge.act(
            tabID: tabID, ref: resolvedRef, action: action, text: text, clearFirst: clearFirst,
            expectedGeneration: expectedGeneration, place: place)
        if result.ok { invalidatePendingGrantsOnMutation() }
        return result
    }

    /// The browser, and the tab in it that `resolveAndAuthorizeTabID` finds for a call.
    private func tabToUse(
        from args: [String: Any], uses context: AgentPolicyContext? = nil
    ) async throws -> (any OhmBrowserBridge, UUID) {
        let bridge = try requireBridge()
        return (bridge, try await resolveAndAuthorizeTabID(from: args, bridge: bridge, uses: context))
    }

    /// The tab `args` name, or the one the turn works in. `uses` is the context of a call that acts in the tab, which
    /// only the agent's own tabs and the ones the person let it use take; reading asks for less.
    private func resolveAndAuthorizeTabID(
        from args: [String: Any], bridge: any OhmBrowserBridge, uses context: AgentPolicyContext? = nil
    ) async throws -> UUID {
        let candidateID: UUID
        if let raw = Self.rawTabID(args) {
            if let parsed = UUID(uuidString: raw) {
                candidateID = parsed
            } else if raw.count >= 6 {
                let prefix = raw.lowercased()
                let matches = await bridge.listTabs(includePrivate: false).filter {
                    $0.id.uuidString.lowercased().hasPrefix(prefix)
                }
                guard matches.count == 1 else {
                    throw AgentDispatchError.invalidArguments(
                        matches.isEmpty
                            ? "Invalid 'tabID': no open tab starts with '\(raw)'"
                            : "Ambiguous 'tabID': multiple open tabs start with '\(raw)'")
                }
                candidateID = matches[0].id
            } else {
                throw AgentDispatchError.invalidArguments("Invalid 'tabID'")
            }
        } else if let meant = await tabMeant(by: args, bridge: bridge, acts: context != nil) {
            candidateID = meant
        } else if let attachedTabID {
            candidateID = attachedTabID
        } else if attachedTabIDs.count == 1, let onlyID = attachedTabIDs.first {
            candidateID = onlyID
        } else if context != nil, personRequest != nil,
            let own = await visibleTabs(on: bridge).last(where: \.isAgentTab)
        {
            candidateID = own.id
        } else if let active = await bridge.activeTabID() {
            candidateID = active
        } else {
            throw AgentDispatchError.noTabSelected
        }
        let tab = try await readableTab(candidateID, bridge: bridge)
        guard personRequest != nil else {
            if !attachedTabIDs.isEmpty && !attachedTabIDs.contains(candidateID) {
                throw AgentDispatchError.tabOutOfScope(tabID: candidateID)
            }
            return candidateID
        }
        var gate = AgentTabGate()
        gate.look(
            isOwn: tab.isAgentTab || hiddenCopyIDs.contains(tab.id),
            isGranted: grantedTabIDs.contains(tab.id) || asksFor(tab), isTakenOut: false)
        if gate.use() { return candidateID }
        guard let context else {
            // With nothing attached the agent may read the person's tabs to find what they mean.
            guard grantedTabIDs.isEmpty else { throw AgentDispatchError.tabOutOfScope(tabID: candidateID) }
            return candidateID
        }
        let name = tab.title.isEmpty ? URL(string: tab.urlString)?.host ?? "tab" : tab.title
        if await context.currentPermissions().hasFullAccess {
            // A tab it names is one it means. Without a name, the page the person is on stays as it is.
            guard Self.rawTabID(args) != nil else {
                throw AgentDispatchError.blockedByPolicy(
                    "“\(name)” is the user's own tab. Pass its tabID if they want it used, or open the page in your own tab with browser_open; it shares their sign-ins."
                )
            }
            grantedTabIDs.insert(tab.id)
            return candidateID
        }
        try await authorize(
            AgentApprovalRequest(
                toolName: "browser_act", domain: URL(string: tab.urlString)?.host ?? "",
                actionSummary: "Use your tab “\(name)”", reversibility: .irreversible, tabID: tab.id,
                targetOrigin: Self.strictCanonicalOrigin(forURLString: tab.urlString), kind: .submit,
                reason: "Ask works in tabs of its own unless you let it use one of yours."),
            asksAlways: true, context: context)
        grantedTabIDs.insert(tab.id)
        return candidateID
    }

    /// The tab a call means that names none. A ref is the last outline's. Then comes the tab the agent picked, for an
    /// action the one it last looked at, the one the person looks at when it is the chat's or attached, and the one the
    /// chat used last.
    private func tabMeant(by args: [String: Any], bridge: any OhmBrowserBridge, acts: Bool) async -> UUID? {
        let tabs = await visibleTabs(on: bridge)
        let used = usedTab.flatMap { used in tabs.contains { $0.id == used.id } ? used : nil }
        if args["ref"] != nil || args["actions"] != nil, let outlinedTabID,
            tabs.contains(where: { $0.id == outlinedTabID })
        {
            return outlinedTabID
        }
        if let pickedTabID { return pickedTabID }
        if acts, let used, used.isThisTurn { return used.id }
        if let shownID = await bridge.activeTabID(), let shown = tabs.first(where: { $0.id == shownID }),
            attachedTabIDs.contains(shownID) || (personRequest != nil && (shown.isAgentTab || asksFor(shown)))
        {
            return shownID
        }
        return used?.id
    }

    /// The open tab `id`, unless it is private or the person took it out of the chat.
    func readableTab(_ id: UUID, bridge: any OhmBrowserBridge) async throws -> AgentTabSummary {
        try await refuseTakenOut(id)
        guard let tab = await bridge.listTabs(includePrivate: true).first(where: { $0.id == id })
        else { throw AgentDispatchError.tabClosed(address: readAddresses[id]) }
        guard !tab.isPrivate else { throw AgentDispatchError.privateSpaceReadBlocked }
        readAddresses[id] = tab.urlString
        Self.reachedTabs?.ids.withLock { _ = $0.insert(id) }
        // A hidden copy is only ever used by its ID, or a ref of its outline.
        if !hiddenCopyIDs.contains(id) { usedTab = (id, true) }
        return tab
    }

    private func refuseTakenOut(_ id: UUID) async throws {
        var gate = AgentTabGate()
        gate.look(
            isOwn: false, isGranted: false, isTakenOut: await bridge?.takenOutTabs().contains(id) ?? false)
        guard gate.read() else { throw AgentDispatchError.tabTakenOut }
    }

    /// Whether the person's request names `tab`: its site, its title, or their tabs as such.
    private func asksFor(_ tab: AgentTabSummary) -> Bool {
        guard let personRequest else { return false }
        let words = Self.wordBoundaryText(personRequest)
        let names = { (phrases: [String]) in phrases.contains { words.contains(" \($0) ") } }
        if names(["my tabs", "all tabs", "open tabs", "other tabs"]) { return true }
        if tab.isActive, names(["this tab", "this page", "current tab", "current page"]) { return true }
        let site = URL(string: tab.urlString).map { PublicSuffix.etldPlusOne(for: $0) } ?? ""
        let label = site.split(separator: ".").first.map(String.init) ?? ""
        let title = Self.wordBoundaryText(tab.customTitle ?? tab.title)
        guard words.contains(" tab ") || words.contains(" tabs ") || words.contains(" my ") else { return false }
        return label.count > 2 && words.contains(" \(label) ") || title.count > 6 && words.contains(title)
    }

    private func resolveTabURLString(tabID: UUID, bridge: any OhmBrowserBridge) async -> String {
        await visibleTabs(on: bridge).first(where: { $0.id == tabID })?.urlString ?? ""
    }

    private func encodeNote(_ file: MemoryNoteFile) -> String {
        OhmJSON.string([
            "id": file.metadata.id, "path": file.path.relativePath, "title": file.title, "content": file.body,
        ])
    }

    private func readApprovedNote(id: String, path: String?, vault: MemoryVault, access: MemoryAccessContext)
        async throws -> String
    {
        guard let file = try await vault.readApprovedNote(blockID: id, context: access),
            path == nil || file.path.relativePath == path
        else {
            throw AgentDispatchError.invalidArguments("No approved memory note \(path ?? id) in this Space")
        }
        return encodeNote(file)
    }

    private func settleAfterAction(mayNavigate: Bool, tabID: UUID, bridge: any OhmBrowserBridge) async {
        guard mayNavigate else { return }
        try? await Task.sleep(for: .milliseconds(5))
        await bridge.waitForNavigationSettle(tabID: tabID, timeoutMs: 1_500)
    }

    // MARK: - Static Utilities

    /// What `AgentPaymentCheck` needs of a page: its title and headings, its text, and whether it takes a card, in its
    /// own fields or a payment provider's frame.
    public static let paymentPageQuery = """
        (() => {
          const text = (document.body?.innerText || '').slice(0, 60000);
          const title = [document.title, ...Array.from(document.querySelectorAll('h1,h2,[role=dialog] h3'))
            .slice(0, 8).map((h) => h.innerText || '')].join(' ').slice(0, 1000);
          const card = /cc-(number|csc|exp)|card.?(number|num|cvc|cvv|code)|cvv|cvc|security.?code/i;
          const shown = (el) => !!(el.offsetWidth || el.offsetHeight || el.getClientRects().length);
          const fields = Array.from(document.querySelectorAll('input')).some((el) => shown(el) && card.test(
            [el.autocomplete, el.name, el.id, el.placeholder, el.getAttribute('aria-label') || ''].join(' ')));
          const frames = Array.from(document.querySelectorAll('iframe')).some((el) => shown(el) &&
            /js\\.stripe\\.com\\/v3\\/elements|elements-inner-(card|payment)|braintree|adyen|checkoutshopper|card.*(number|input)|secure payment/i
              .test((el.src || '') + ' ' + (el.title || '') + ' ' + (el.name || '')));
          return JSON.stringify({ title, text, hasCardFields: fields || frames });
        })()
        """

    /// What a question about a step of signing in that only the person can do is called.
    public static let signInTool = "browser_wait_for_sign_in"
    private static let signInPollInterval: Duration = .milliseconds(700)

    /// The size of what the page shows at once, in its own pixels.
    public static let viewportQuery = "JSON.stringify([innerWidth, innerHeight])"

    public static func safeEvaluateExpression(for query: String) -> String? {
        switch query {
        case "title": "document.title || ''"
        case "url": "location.href || ''"
        case "selection": "(window.getSelection ? String(window.getSelection()) : '')"
        case "headings":
            "JSON.stringify(Array.from(document.querySelectorAll('h1,h2,h3,h4,h5,h6')).slice(0,50).map(h => (h.innerText || h.textContent || '').trim()).filter(Boolean))"
        case "status_text":
            "JSON.stringify(Array.from(document.querySelectorAll('[role=status],[role=alert],[aria-live]')).slice(0,20).map(el => (el.innerText || el.textContent || '').trim()).filter(Boolean))"
        case "visible_text":
            "(document.body && document.body.innerText ? document.body.innerText.replace(/\\s+/g, ' ').trim().slice(0, 4000) : '')"
        case "links_count": "String(document.querySelectorAll('a[href]').length)"
        case "payment_page": paymentPageQuery
        case "viewport": viewportQuery
        case "signs_of_sign_in": SignedInSigns.pageQuery
        default: nil
        }
    }

    /// Whether a button lets another service into an account, or deletes one. Its own name decides: the site's address
    /// and a typed text say nothing about what a press does. Payments are `AgentPaymentCheck`'s.
    static func grantsAccessOrDeletesAccount(targetName: String) -> Bool {
        let words = wordBoundaryText(targetName)
        return ["authorize", "grant access", "allow access", "delete account", "close account"]
            .contains { words.hasPrefix(" \($0) ") } || words.contains(" delete my account ")
    }

    private static func isAddress(_ text: String?) -> Bool {
        text?.range(of: #"^\s*[^\s@]+@[^\s@]+\.[^\s@]+\s*$"#, options: .regularExpression) != nil
    }

    private static func takesAddress(_ field: String) -> Bool {
        let words = wordBoundaryText(field)
        return ["email", "e mail", "username", "user name", "login"].contains { words.contains(" \($0) ") }
    }

    /// Whether pressing `ref` saves a file.
    static func downloads(_ ref: PageRef?) -> Bool {
        guard let ref else { return false }
        if wordBoundaryText(ref.name).hasPrefix(" download ") { return true }
        let file = ref.href.flatMap(URL.init(string:))?.pathExtension.lowercased() ?? ""
        return [
            "zip", "dmg", "pkg", "exe", "msi", "tar", "gz", "7z", "rar", "iso", "apk", "csv", "xls", "xlsx", "doc",
            "docx", "ppt", "pptx", "ics",
        ].contains(file)
    }

    static func wordBoundaryText(_ text: String) -> String {
        var out = " "
        var afterLowercase = false
        for ch in text {
            guard ch.isLetter || ch.isNumber else {
                if out.last != " " { out.append(" ") }
                afterLowercase = false
                continue
            }
            if ch.isUppercase && afterLowercase { out.append(" ") }
            out.append(contentsOf: ch.lowercased())
            afterLowercase = ch.isLowercase || ch.isNumber
        }
        if out.last != " " { out.append(" ") }
        return out
    }

    public static func isLocalDevelopmentURL(_ url: URL?) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased() else { return false }
        if scheme == "file" { return true }
        guard scheme == "http" || scheme == "https" else { return false }
        let host = (url.host ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host.hasSuffix(".localhost") || host == "::1" { return true }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        return octets.count == 4 && octets.first == "127" && octets.allSatisfy { UInt8($0) != nil }
    }

    static func isSensitiveURL(_ url: URL) -> Bool {
        let host = (url.host ?? "").lowercased()
        if host.hasPrefix("docs.") || host.hasPrefix("developer.") || host.hasPrefix("developers.")
            || host.hasSuffix(".readthedocs.io") || host == "en.wikipedia.org"
        {
            return false
        }
        let sensitive: Set<String> = [
            "checkout", "oauth", "oauth2", "authorize", "pay", "payment", "payments", "billing",
        ]
        return url.pathComponents.contains { sensitive.contains($0.lowercased()) }
    }

    private static func string(_ name: String, in args: [String: Any]) throws -> String {
        guard let value = args[name] as? String else { throw AgentDispatchError.invalidArguments("Missing '\(name)'") }
        return value
    }

    static func rawTabID(_ args: [String: Any]) -> String? {
        (args["tabID"] ?? args["tabId"] ?? args["tab_id"]) as? String
    }

    static func compactPageExcerpt(
        _ paragraphs: [String], maxChars: Int = 4000,
        footer: String = "[excerpt truncated; call browser_read for full page]"
    ) -> String? {
        guard maxChars > 0 else { return nil }
        let cleaned = paragraphs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return nil }
        let full = cleaned.joined(separator: "\n\n")
        guard full.count > maxChars else { return full }
        let budget = maxChars - footer.count - 2
        guard budget > 0 else { return String(full.prefix(maxChars)) }

        var kept: [String] = []
        var used = 0
        for paragraph in cleaned {
            let extra = kept.isEmpty ? paragraph.count : (2 + paragraph.count)
            if used + extra <= budget {
                kept.append(paragraph)
                used += extra
            } else {
                break
            }
        }
        if kept.isEmpty, let first = cleaned.first {
            let prefix = first.prefix(budget)
            let clipped = prefix.lastIndex(where: \.isWhitespace).map { prefix[..<$0] } ?? prefix
            let trimmed = String(clipped).trimmingCharacters(in: .whitespacesAndNewlines)
            kept.append(trimmed.isEmpty ? String(prefix) : trimmed)
        }
        return kept.joined(separator: "\n\n") + "\n\n" + footer
    }

    private static func readPageWithTimeout(
        bridge: any OhmBrowserBridge, tabID: UUID, timeout: Duration
    ) async -> AgentPageReadResult? {
        // Whichever comes first ends the stream, as cancelling the caller does. The read itself may not notice either.
        let (pages, answer) = AsyncStream.makeStream(of: AgentPageReadResult.self)
        let reader = Task {
            if let page = try? await bridge.readPage(tabID: tabID) { answer.yield(page) }
            answer.finish()
        }
        let timer = Task {
            try? await Task.sleep(for: timeout)
            answer.finish()
        }
        defer {
            reader.cancel()
            timer.cancel()
        }
        return await pages.first { _ in true }
    }

    static func compactSnapshotTree(
        _ tree: String, maxChars: Int = 4000, footer: String = "... (truncated; call browser_snapshot for full tree)"
    ) -> String {
        guard tree.count > maxChars else { return tree }
        let prefix = tree.prefix(max(0, maxChars - footer.count - 1))
        let kept = prefix.lastIndex(of: "\n").map { prefix[..<$0] } ?? prefix
        return String(kept) + "\n" + footer
    }

    static func humanSensitiveURLApprovalTitle(for url: URL) -> String {
        let host = (url.host?.isEmpty == false ? url.host : nil) ?? "this site"
        let lower = url.path.lowercased()
        if lower.contains("checkout") || lower.contains("pay") || lower.contains("billing") {
            return "Open checkout on \(host)"
        }
        if lower.contains("login") || lower.contains("signin") || lower.contains("oauth") || lower.contains("auth") {
            return "Open the sign-in page on \(host)"
        }
        return "Open \(host)"
    }

    static func paymentApprovalTitle(amount: String?, targetName: String?, domain: String) -> String {
        let site = domain.isEmpty ? "this site" : domain
        let name = targetName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let press = name.isEmpty ? "" : " (“\(name)”)"
        return amount.map { "Pay \($0) on \(site)\(press)" } ?? "Pay on \(site)\(press)"
    }

    static func humanActionApprovalTitle(action: String, targetName: String?, domain: String, isIrreversible: Bool)
        -> String
    {
        let host = domain.isEmpty ? "this site" : domain
        let cleanTarget = targetName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if isIrreversible
            && (cleanTarget.isEmpty || cleanTarget.lowercased().contains("order")
                || cleanTarget.lowercased().contains("pay") || cleanTarget.lowercased().contains("checkout"))
        {
            return "Place order on \(host)"
        }
        let targetClause = cleanTarget.isEmpty ? "" : " \u{201C}\(cleanTarget)\u{201D}"
        switch action.lowercased() {
        case "click": return cleanTarget.isEmpty ? "Continue on \(host)" : "Click\(targetClause) on \(host)"
        case "type", "fill": return cleanTarget.isEmpty ? "Type on \(host)" : "Type into\(targetClause) on \(host)"
        case "submit", "press": return cleanTarget.isEmpty ? "Submit on \(host)" : "Submit\(targetClause) on \(host)"
        default: return cleanTarget.isEmpty ? "Continue on \(host)" : "Use\(targetClause) on \(host)"
        }
    }

    private static func refMatches(_ candidate: PageRef, target: String) -> Bool {
        if candidate.raw == target { return true }
        if candidate.frameID == 0 { return "e\(candidate.elementIndex)" == target }
        return "f\(candidate.frameID)e\(candidate.elementIndex)" == target
    }

    /// Whether a control's name says it sends, deletes or commits something, wherever in the name: "Yes, delete this
    /// repository". A link's name is often a title, so only its first words count.
    static func isSubmitSendOrDelete(
        action: String, ref: String, targetName: String? = nil, text: String?, isLink: Bool = false
    ) -> Bool {
        let words = wordBoundaryText(targetName ?? "")
        let verbs = [
            "submit", "resubmit", "send", "resend", "post", "repost", "publish", "delete", "remove", "confirm", "pay",
            "buy", "sign in", "log in", "sign up", "trash", "erase", "discard", "destroy", "wipe", "uninstall",
            "deactivate", "revoke", "unsubscribe", "transfer", "leave", "reset", "approve", "merge", "invite",
            "purchase", "subscribe", "donate", "register", "create account", "place order", "apply now",
            "cancel subscription", "cancel membership", "cancel plan", "cancel order", "end subscription",
        ]
        return action == "submit" || verbs.contains { isLink ? words.hasPrefix(" \($0) ") : words.contains(" \($0) ") }
    }

    /// Whether Enter in the field sends what it holds, as in a chat or a form. A search only looks something up.
    private static func sendsOnEnter(_ field: PageRef) -> Bool {
        let role = field.role.lowercased()
        guard field.isEditable || ["textbox", "combobox", "spinbutton"].contains(role) else { return false }
        let words = wordBoundaryText(field.name)
        return role != "searchbox" && !["search", "find", "filter"].contains { words.contains(" \($0) ") }
    }

    private static func redactTelemetry(_ text: String) -> String {
        MemoryRiskScanner.scrubSecrets(SecretRedactor.redact(text)).scrubbed
    }

    private func recordPageRead(_ page: AgentPageReadResult, in tabID: UUID) async {
        recordReadOrigin(Self.strictCanonicalOrigin(forURLString: page.url))
        await recordText(
            page.paragraphs.joined(separator: "\n"), url: page.url, isSignedIn: showsSignIn(page, in: tabID),
            links: page.links.map(\.url))
    }

    private func showsSignIn(_ page: AgentPageReadResult, in tabID: UUID) async -> Bool {
        if SignedInSigns.areShown(
            in: page.paragraphs.joined(separator: "\n"), controls: page.links.map(\.text),
            addresses: page.links.map(\.url))
        {
            return true
        }
        return await offersSignOut(in: tabID)
    }

    /// Whether a link or form of the page signs out, on screen or folded away in a menu.
    private func offersSignOut(in tabID: UUID) async -> Bool {
        (try? await bridge?.evaluateReadOnly(tabID: tabID, expression: SignedInSigns.pageQuery)) == "yes"
    }

    /// Marks the page at `url` as one the person is signed in to when it shows so, and keeps what such a page and a file
    /// say, for `SignedInTextLedger`.
    private func recordText(_ text: String, url: String, isSignedIn: Bool, links: [String]) {
        if let file = URL(string: url), file.isFileURL {
            return signedInText.record(text, fromFile: file.lastPathComponent, links: links)
        }
        guard let origin = Self.strictCanonicalOrigin(forURLString: url) else { return }
        guard isSignedIn || credentialedOrigins.contains(origin) else { return }
        markCredentialed(origin: origin)
        signedInText.record(text, from: origin, links: links)
    }

    private func recordReadOrigin(_ origin: String?) {
        scopeTaintGate.markReadUntrusted()
        if let origin {
            lastReadOrigin = origin
        }
    }

    private func markCredentialed(origin: String?) {
        scopeTaintGate.markReadCredentialed()
        guard let origin, let canonical = Self.strictCanonicalOrigin(forURLString: origin) else { return }
        credentialedOrigins.removeAll { $0 == canonical }
        credentialedOrigins.append(canonical)
    }

    /// The turn read something of the person's that is no page, which `name` tells them.
    private func markPrivate(_ name: String) {
        scopeTaintGate.markReadCredentialed()
        privateRead = name
    }

    /// The page that made the turn a signed-in one, another site's than `targetOrigin` first, and the latest of them.
    private func credentialedSourceOrigin(forTargetOrigin targetOrigin: String?) -> String? {
        credentialedOrigins.last { $0 != targetOrigin } ?? credentialedOrigins.last
    }

    private static func strictCanonicalOrigin(for url: URL) -> String? {
        guard let origin = ProbeScript.originString(for: url), origin != "null" else { return nil }
        return origin.lowercased()
    }

    fileprivate static func strictCanonicalOrigin(forURLString raw: String) -> String? {
        URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap(strictCanonicalOrigin(for:))
    }

    private static func canonicalOrigin(for url: URL) -> String? {
        strictCanonicalOrigin(for: url) ?? url.host?.lowercased()
    }

    private static func isBoolean(_ value: Any?) -> Bool {
        guard let value else { return false }
        if type(of: value) == Bool.self { return true }
        return (value as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } == true
    }

    private static func finiteNumber(_ value: Any?) -> Double? {
        if let n = value as? NSNumber { return n.doubleValue.isFinite ? n.doubleValue : nil }
        if let s = value as? String, let d = Double(s.trimmingCharacters(in: .whitespacesAndNewlines)), d.isFinite {
            return d
        }
        return nil
    }

    static func intArg(_ value: Any?) -> Int? {
        guard !isBoolean(value) else { return nil }
        if let i = value as? Int { return i }
        if let s = value as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        guard let d = finiteNumber(value), d >= Double(Int.min), d < Double(Int.max) else { return nil }
        return Int(d)
    }

    static func doubleArg(_ value: Any?) -> Double? { isBoolean(value) ? nil : finiteNumber(value) }

    static func listLimit(_ value: Any?) -> Int { max(intArg(value) ?? 50, 1) }

    private func decodeArguments(_ raw: String) throws -> [String: Any] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [:] }
        guard let data = trimmed.data(using: .utf8),
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw AgentDispatchError.invalidArguments("Arguments must be a JSON object") }
        return obj
    }

    private func encodeCodable<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try Self.jsonEncoder.encode(value), as: UTF8.self)
    }
}
