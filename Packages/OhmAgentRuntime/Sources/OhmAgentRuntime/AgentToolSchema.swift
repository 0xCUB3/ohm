import Foundation
import OhmCore
import OhmMemory
import OhmPageProbe
import Synchronization
import UniformTypeIdentifiers

// MARK: - Types

/// Legacy observations keep their row IDs. Only block revisions can be passed to activity_read.
private struct ActivityToolRow: Encodable {
    let id: Int64?
    let revisionId: Int64?
    let lastSeenAt: Date
    let appName: String
    let windowTitle: String
    let summaryText: String
    let seenCount: Int
    let timestamp: Date?
    let bundleID: String?
    let url: String?
    let contentHash: String?
    let kind: ContextCaptureKind?
    let totalChars: Int?
    let coverage: ContextCoverage?
    let readTool: String?
}

private struct ActivityReadMode: Sendable {
    // MARK: - Static Variables

    static let overview = ActivityReadMode(name: "overview", limit: nil, compact: true)
    static let compact = ActivityReadMode(name: "compact", limit: 200, compact: true)
    static let full = ActivityReadMode(name: "full", limit: 100, compact: false)
    static let all = [overview, compact, full]

    // MARK: - Variables

    let name: String
    let limit: Int?
    let compact: Bool

    // MARK: - Actions - Rows

    func row(_ revision: ContextRevisionSummary, snippet: String? = nil) -> ActivityToolRow {
        ActivityToolRow(
            id: nil, revisionId: revision.id, lastSeenAt: revision.lastSeenAt,
            appName: revision.appName.isEmpty ? revision.bundleID : revision.appName,
            windowTitle: String(revision.title.prefix(120)),
            summaryText: String((snippet ?? revision.previewText).prefix(280)),
            seenCount: revision.seenCount, timestamp: compact ? nil : revision.capturedAt,
            bundleID: compact ? nil : revision.bundleID, url: compact ? nil : revision.canonicalURL,
            contentHash: nil, kind: revision.kind, totalChars: revision.totalChars, coverage: revision.coverage,
            readTool: "activity")
    }
}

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
        (self.name, self.label, self.placeholder, self.hint, self.isOptional, self.isMultiline, self.isSecret) = (
            name, label, placeholder, hint, isOptional, isMultiline, isSecret
        )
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
        (
            self.requestID, self.title, self.reason, self.fields, self.delivery, self.ttlSeconds,
            self.threadTitle, self.providerName, self.workspaceName
        ) = (requestID, title, reason, fields, delivery, ttlSeconds, threadTitle, providerName, workspaceName)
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

    public init(approved: Bool, values: [String: String]) { (self.approved, self.values) = (approved, values) }
}

public struct AgentWatchedDownload: Codable, Sendable, Equatable {
    public let id: UUID
    public let downloadID: UUID
    public let title: String
    public let state: String
    public let path: String?

    public init(id: UUID, downloadID: UUID, title: String, state: String, path: String?) {
        self.id = id
        self.downloadID = downloadID
        self.title = title
        self.state = state
        self.path = path
    }
}

public protocol AgentDownloadWatchHost: Sendable {
    func watchDownload(id: UUID, title: String?, threadID: UUID) async throws -> AgentWatchedDownload
    func unwatchDownload(id: UUID, threadID: UUID) async -> Bool
    func listWatchedDownloads(threadID: UUID) async -> [AgentWatchedDownload]
}

/// Optional extension for hosts supporting reactive wake notifications.
public protocol AgentThreadLifecycleHost: Sendable {
    func enqueueWake(source: String, outcome: String, summary: String, taskIDs: [String], prompt: String, mode: String)
        async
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
    public static func validateFieldName(_ name: String) throws {
        let valid =
            (1...64).contains(name.count)
            && name.unicodeScalars.allSatisfy {
                ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0)
                    || $0 == "_" || $0 == "-"
            }
        guard valid else {
            throw AgentDispatchError.invalidArguments(
                "Invalid secret field name '\(name)': use 1-64 ASCII letters, digits, '_' or '-'.")
        }
    }
    public static func validateFields(_ fields: [SecretRequestField]) throws {
        guard !fields.isEmpty, fields.count <= maxFields else {
            throw AgentDispatchError.invalidArguments("request_secret requires 1 to \(maxFields) fields")
        }
        var seen: Set<String> = []
        for field in fields {
            try validateFieldName(field.name)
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
        for name in values.keys { try Self.validateFieldName(name) }
        sweepExpired()
        let dir = try ensureSessionDirectory()
        var (paths, created) = ([String: String](), [String]())
        do {
            for (name, value) in values {
                let path = dir.appending(path: "\(name)-\(UUID().uuidString.prefix(8).lowercased())").path
                let fd = Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
                guard fd >= 0 else {
                    throw AgentDispatchError.blockedByPolicy("Failed to create secret temp file (\(errno)).")
                }
                created.append(path)
                defer { Darwin.close(fd) }
                guard PrivateFile.writeAll(Data(value.utf8), to: fd) else {
                    throw AgentDispatchError.blockedByPolicy("Failed to write secret temp file (\(errno)).")
                }
                var st = stat()
                guard fstat(fd, &st) == 0, (st.st_mode & 0o777) == 0o600, st.st_uid == geteuid() else {
                    throw AgentDispatchError.blockedByPolicy("Secret temp file permissions failed verification.")
                }
                paths[name] = path
            }
        } catch {
            for path in created { unlink(path) }
            if batches.isEmpty { removeSessionDirectory() }
            throw error
        }
        let expiresAt = ContinuousClock.now + .seconds(Self.clampedTTL(ttlSeconds))
        batches.append(FileBatch(paths: created, expiresAt: expiresAt))
        scheduleExpirySweep()
        return paths
    }
    func signingSecret(at path: String) throws -> String {
        sweepExpired()
        guard batches.contains(where: { $0.paths.contains(path) }) else {
            throw AgentDispatchError.blockedByPolicy("Use a current request_secret file from this session.")
        }
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFREG,
            info.st_mode & 0o777 == 0o600, let data = try file.read(upToCount: 8193), data.count <= 8192,
            let secret = String(data: data, encoding: .utf8), !secret.isEmpty
        else { throw CocoaError(.fileReadNoPermission) }
        return secret
    }

    public func cleanup() {
        expiryTask?.cancel()
        (expiryTask, batches) = (nil, [])
        removeSessionDirectory()
    }
    private func sweepExpired(now: ContinuousClock.Instant = .now) {
        batches = batches.filter { batch in
            guard batch.expiresAt <= now else { return true }
            for path in batch.paths { unlink(path) }
            return false
        }
        if batches.isEmpty { removeSessionDirectory() } else { scheduleExpirySweep() }
    }
    private func scheduleExpirySweep() {
        expiryTask?.cancel()
        expiryTask = nil
        guard let nextExpiry = batches.map(\.expiresAt).min() else { return }
        expiryTask = Task { [weak self] in
            try? await Task.sleep(for: max(.zero, ContinuousClock.now.duration(to: nextExpiry)))
            if !Task.isCancelled { await self?.sweepExpired() }
        }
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
    public let kind: ProposedBrowserAction.Kind?
    public let signedInTextSource: String?
    public private(set) var reason: String?
    public var computer: ComputerQuestion?
    public var folder: String?
    public var appName: String?
    public var signInNeed: SignInNeed?
    /// When true, the host must always show an explicit confirmation card and
    /// never auto-approve via hands-free mode or trusted sites.
    public let requiresExplicitConfirmation: Bool
    /// Key-value diff rows (`"Setting": "Old -> New"`, `"Scope": "All Spaces"`)
    /// shown on the native confirmation card.
    public let fieldDiffs: [String: String]
    /// Primary confirm button label, such as `"Apply Fix"` or `"Undo Fix"`.
    public let actionVerb: String?

    public init(
        requestID: UUID = UUID(), toolName: String, domain: String, actionSummary: String,
        reversibility: ReversibilityLevel, tabID: UUID? = nil, ref: String? = nil, detail: String? = nil,
        scopeTaint: ScopeTaintGate? = nil, sourceOrigin: String? = nil, targetOrigin: String? = nil,
        kind: ProposedBrowserAction.Kind? = nil, signedInTextSource: String? = nil,
        reason: String? = nil, signInNeed: SignInNeed? = nil,
        requiresExplicitConfirmation: Bool = false, fieldDiffs: [String: String] = [:], actionVerb: String? = nil
    ) {
        (self.requestID, self.toolName, self.domain, self.actionSummary, self.reversibility) = (
            requestID, toolName, domain, actionSummary, reversibility
        )
        (self.tabID, self.ref, self.detail, self.scopeTaint, self.sourceOrigin, self.targetOrigin) = (
            tabID, ref, detail, scopeTaint, sourceOrigin, targetOrigin
        )
        (self.kind, self.signedInTextSource, self.reason, self.signInNeed) = (
            kind, signedInTextSource, reason, signInNeed
        )
        (self.requiresExplicitConfirmation, self.fieldDiffs, self.actionVerb) = (
            requiresExplicitConfirmation, fieldDiffs, actionVerb
        )
    }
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
    /// A call of a tool from one of the person's own MCP servers, with what it is given.
    static func ofMCPTool(_ tool: String, summary: String, arguments: Any?) -> AgentApprovalRequest {
        let detail = arguments.map { OhmJSON.string($0) }.flatMap { $0 == "{}" ? nil : $0 }
        return AgentApprovalRequest(
            toolName: ApprovalTextSanitizer.bounded(tool, limit: 128), domain: "",
            actionSummary: ApprovalTextSanitizer.bounded(summary, limit: 180), reversibility: .irreversible,
            detail: detail.map { ApprovalTextSanitizer.bounded($0, limit: 16_000) }, kind: .command)
    }
    func withScopeContext(taint: ScopeTaintGate, sourceOrigin: String?, reason: String? = nil)
        -> AgentApprovalRequest
    {
        var request = self
        (request.scopeTaint, request.sourceOrigin, request.reason) = (taint, sourceOrigin, reason ?? self.reason)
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
            kind: kind, origin: canonicalTarget, targetSummary: actionSummary,
            signedInTextSource: signedInTextSource)
    }
}

public struct AgentPolicyContext: Sendable {
    public let isPrivateSpace: Bool
    public let trustDialMode: TrustDialMode
    public let autoStartDriving: Bool
    public let isHumanDirectAction: Bool
    public let computerUseEnabled: Bool
    /// True only for Ohm's own internal Ask turns; false for external MCP clients so self-heal tools
    /// (`ohm_diagnose`, `ohm_repair`) are blocked even via nested `browser_repl` dispatch.
    public let allowInternalAskTools: Bool
    public let memoryAccess: MemoryAccessContext?
    public let approvalHandler: (@Sendable (AgentApprovalRequest) async -> Bool)?
    public let workspaceApprovalHandler: (@Sendable (WorkspaceApprovalRequest) async -> WorkspaceApprovalDecision)?
    public let onWorkspaceBound: (@Sendable (WorkspaceBindingEvent) async -> Void)?
    public let permissions: (@Sendable () async -> AgentPermissions)?
    public let onVaultUsed: (@Sendable (VaultUse) async -> Void)?
    public let excludedToolNames: Set<String>

    public init(
        isPrivateSpace: Bool = false, trustDialMode: TrustDialMode = .ask, autoStartDriving: Bool = true,
        isHumanDirectAction: Bool = false, computerUseEnabled: Bool = false, allowInternalAskTools: Bool = false,
        memoryAccess: MemoryAccessContext? = nil,
        approvalHandler: (@Sendable (AgentApprovalRequest) async -> Bool)? = nil,
        workspaceApprovalHandler: (@Sendable (WorkspaceApprovalRequest) async -> WorkspaceApprovalDecision)? = nil,
        onWorkspaceBound: (@Sendable (WorkspaceBindingEvent) async -> Void)? = nil,
        permissions: (@Sendable () async -> AgentPermissions)? = nil,
        onVaultUsed: (@Sendable (VaultUse) async -> Void)? = nil, excludedToolNames: Set<String> = []
    ) {
        (self.isPrivateSpace, self.trustDialMode, self.autoStartDriving, self.isHumanDirectAction) = (
            isPrivateSpace, trustDialMode, autoStartDriving, isHumanDirectAction
        )
        (self.computerUseEnabled, self.allowInternalAskTools, self.memoryAccess, self.approvalHandler) = (
            computerUseEnabled, allowInternalAskTools, memoryAccess, approvalHandler
        )
        (self.workspaceApprovalHandler, self.onWorkspaceBound, self.permissions, self.onVaultUsed) = (
            workspaceApprovalHandler, onWorkspaceBound, permissions, onVaultUsed
        )
        self.excludedToolNames = excludedToolNames
    }
    public func withExcludedToolNames(_ excluded: Set<String>) -> AgentPolicyContext {
        guard !excluded.isEmpty else { return self }
        return AgentPolicyContext(
            isPrivateSpace: isPrivateSpace, trustDialMode: trustDialMode, autoStartDriving: autoStartDriving,
            isHumanDirectAction: isHumanDirectAction, computerUseEnabled: computerUseEnabled,
            allowInternalAskTools: allowInternalAskTools, memoryAccess: memoryAccess,
            approvalHandler: approvalHandler, workspaceApprovalHandler: workspaceApprovalHandler,
            onWorkspaceBound: onWorkspaceBound, permissions: permissions, onVaultUsed: onVaultUsed,
            excludedToolNames: excludedToolNames.union(excluded))
    }
    func currentPermissions() async -> AgentPermissions {
        await permissions?() ?? AgentPermissions(mode: trustDialMode)
    }
    public var effectiveMemoryAccess: MemoryAccessContext {
        memoryAccess ?? MemoryAccessContext(spaceID: nil, isPrivateSpace: isPrivateSpace)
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
    case tabOwnedByAnotherAgent(tabID: UUID)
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
            "'\(tool)' is not allowed in \(mode.title) mode, which never changes anything. The person can choose Auto or Full Access in the Agents composer permission menu or Ohm Settings > Agents."
        case .privateSpaceMemoryBlocked: "Sovereign Memory is disabled inside Private Spaces."
        case .privateSpaceReadBlocked: "Private Space tabs and data cannot be read or modified by agents."
        case .tabClosed(let address):
            "That tab isn't open any more, or its Space is locked.\(address.map { " It showed \($0)." } ?? "") Open the page again with browser_open, which shares the user's sign-ins."
        case .tabOwnedByAnotherAgent(let tabID):
            "Tab \(tabID.uuidString) belongs to another agent session. Call browser_tabs to list tabs this session can access, or open the page with browser_open."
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

// MARK: - Tool Catalog

public enum AgentToolCatalog {
    public static let requestSecretToolName = "request_secret"
    public static let askQuestionToolName = "ask_question"
    public static let visualsGuideToolName = "visuals_guide"
    public static let toolSearchToolName = "tool_search"
    public static let toolCallToolName = "tool_call"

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
    private static func ro(
        _ name: String, _ props: [String: Any] = [:], required: [String] = [], additional: Bool? = nil,
        tab: Bool = false, mac: Bool = false
    ) -> AgentToolDefinition {
        schema(
            name, props, required: required, additional: additional, tab: tab, mac: mac,
            readOnly: true, idempotent: true)
    }
    private static func schema(
        _ name: String, _ props: [String: Any] = [:], required: [String] = [], additional: Bool? = nil,
        tab: Bool = false, mac: Bool = false, readOnly: Bool = false, destructive: Bool = false,
        idempotent: Bool = false
    ) -> AgentToolDefinition {
        var properties = props
        if tab { properties["tabID"] = str() }
        if mac { properties["mac"] = str() }
        if name.hasPrefix("browser_") { properties["intent"] = str() }
        var root: [String: Any] = ["type": "object", "properties": properties]
        if !required.isEmpty { root["required"] = required }
        if let additional { root["additionalProperties"] = additional }
        return AgentToolDefinition(
            name: name, inputSchemaJSON: OhmJSON.string(root),
            isReadOnly: readOnly, isDestructive: destructive, isIdempotent: idempotent)
    }
    public static let requestSecretTool: AgentToolDefinition = {
        let s = str()
        return schema(
            requestSecretToolName,
            [
                "title": str("Card heading"), "reason": str("Why needed"),
                "fields": arr(
                    obj(
                        [
                            "name": str("ASCII id"), "label": s, "placeholder": s, "hint": s,
                            "isOptional": bool(false), "isMultiline": bool(false),
                            "secret": bool(true, "false for email/username"),
                        ], required: ["name", "label"]), "1-8 fields"),
                "delivery": en(["file"], "file", "0600 temp files"),
                "ttlSeconds": int(
                    EphemeralSecretVault.defaultTTLSeconds, min: EphemeralSecretVault.minTTLSeconds,
                    max: EphemeralSecretVault.maxTTLSeconds),
            ], required: ["title", "reason", "fields"])
    }()

    public static let askQuestionTool: AgentToolDefinition = {
        let s = str()
        let option = obj(["label": s, "description": s], required: ["label"])
        return schema(
            askQuestionToolName,
            [
                "questions": arr(
                    obj(
                        [
                            "id": s, "header": str("1-2 word topic"), "question": s,
                            "options": arr(option, "0-\(UserQuestionRequest.maxOptions) answers, best first"),
                            "multiSelect": bool(false), "allowsOther": bool(true, "Accept their own words"),
                        ], required: ["question"]), "1-\(UserQuestionRequest.maxQuestions) questions")
            ], required: ["questions"], readOnly: true)
    }()

    private static func browserActFields() -> [String: Any] {
        let (s, n, b) = (str(), num(), bool())
        return [
            "ref": s, "selector": s, "role": s, "name": s, "text": s, "x": n, "y": n, "toRef": s, "toX": n, "toY": n,
            "paths": arr(s), "clearFirst": b, "fileName": s, "contentBase64": s,
            "action": en([
                "click", "doubleclick", "rightclick", "drag", "fill", "type", "press", "select", "hover", "focus",
                "scroll", "upload", "accept", "dismiss",
            ]),
        ]
    }

    /// The full source-of-truth tool catalog. MCP exposes `eagerTools` up front and discovers deferred tools via
    /// `tool_search` + `tool_call`.
    public static let allTools: [AgentToolDefinition] = {
        let (s, n, b, i) = (str(), num(), bool(), int())
        let (t, f, z) = (bool(true), bool(false), int(min: 0))
        let iso = en(["shared", "worktree"], "shared")
        let actShot = browserActFields().merging(["returnSnapshot": b]) { $1 }
        return [
            ro("browser_tabs", additional: false, mac: true),
            schema(
                "browser_open",
                [
                    "url": s, "urls": arr(s), "returnSnapshot": b, "returnRead": b, "background": b,
                ],
                additional: false, mac: true),
            schema("browser_close", additional: false, tab: true, destructive: true),
            schema(
                "browser_navigate",
                [
                    "action": en(["goto", "back", "forward", "reload"], "goto"), "url": s,
                    "engine": en(["compatibility", "default", "chromium", "webkit"], nil, "Reload only"),
                ], additional: false, tab: true, mac: true),
            ro(
                "browser_snapshot", ["interactiveOnly": b, "showHidden": b, "selector": s, "ref": s, "offset": i],
                additional: false, tab: true, mac: true),
            schema("browser_act", actShot, required: ["action"], additional: false, tab: true, mac: true),
            ro(
                "browser_read",
                ["tabIDs": arr(s), "offset": i, "maxChars": i, "maxLinks": z, "grep": s, "hidden": b, "fromTop": b],
                additional: false, tab: true, mac: true),
            ro(
                "browser_screenshot",
                [
                    "annotated": f, "fullPage": f, "ref": s, "selector": s, "part": int(1),
                    "width": int(min: 240, max: 3840), "colorScheme": en(["light", "dark"]),
                    "format": en(["jpeg", "png", "pdf"], "jpeg"), "show": bool(false, "Save sharp image"),
                ], additional: false, tab: true, mac: true),
            ro(
                "browser_fetch", ["url": s, "urls": arr(s), "grep": s, "offset": i, "maxChars": i, "maxLinks": i],
                additional: false),
            ro(
                "browser_search",
                ["query": s, "queries": arr(s), "limit": i, "fetchTop": i, "grep": s, "maxChars": i],
                additional: false),
            schema(
                "browser_login",
                ["id": str("Saved login/passkey id")],
                additional: false, tab: true),
            schema(
                "browser_show",
                [
                    "place": s, "ref": s, "to": en(["top", "bottom"]),
                    "reason": str("Hand this live tab to the person"),
                ], additional: false, tab: true, idempotent: true),
            schema(
                "browser_repl",
                ["code": s, "timeoutSeconds": n],
                required: ["code"], additional: false),
            ro(toolSearchToolName, ["query": s, "queries": arr(s), "detail": s], additional: false),
            schema(toolCallToolName, ["name": s, "arguments": prop("object")], required: ["name"], additional: false),
            schema(
                "computer",
                [
                    "action": en(["state", "act", "steps", "windows"]),
                    "do": en(["click", "type", "key", "set", "select", "scroll", "drag", "menu", "show"]),
                    "app": s, "bundleId": s, "windowId": i, "state": s,
                    "ref": s, "x": n, "y": n, "toRef": s, "toX": n, "toY": n,
                    "button": en(["left", "right"]), "count": i,
                    "modifiers": arr(en(["command", "shift", "option", "control", "fn"])),
                    "text": s, "replace": b, "key": s,
                    "direction": en(["up", "down", "left", "right", "top", "bottom"]), "pages": i,
                    "path": arr(s), "picture": b, "full": b, "open": b, "query": s, "front": b,
                    "region": arr(n), "gone": b, "seconds": n,
                    "steps": arr(obj(["action": s], required: ["action"])),
                ], required: ["action"], destructive: true),
            schema(
                "device",
                [
                    "action": en([
                        "list", "open", "snapshot", "screenshot", "logs", "close",
                        "tap", "doubleTap", "longPress", "swipe", "type", "fill", "key", "button", "rotate",
                        "openURL", "install", "launch", "terminate", "appearance", "location", "statusBar",
                        "pbcopy", "pbpaste",
                    ]),
                    "deviceId": str("UDID, AVD, serial, or name (not needed for list)"),
                    "forceRefresh": f, "includePhysical": t, "owner": str("default"), "returnSnapshot": f,
                    "interactiveOnly": f, "diff": t, "maxDepth": int(min: 6, max: 40),
                    "maxWidth": int(1_024, min: 128, max: 2_048), "format": en(["jpeg", "png"], "jpeg"), "show": f,
                    "lastSeconds": int(30, min: 1, max: 600), "maxLines": int(120, min: 1, max: 1_000),
                    "maxChars": int(8_000, min: 128, max: 32_000), "filter": s, "shutdown": f,
                    "ref": s, "x": n, "y": n, "x2": n, "y2": n, "durationMs": int(min: 50, max: 5_000),
                    "text": s, "code": s, "button": s, "orientation": s, "url": s, "path": s, "bundleId": s,
                    "arguments": arr(s), "appearance": en(["light", "dark"]), "latitude": n, "longitude": n,
                    "time": s, "batteryLevel": int(min: 0, max: 100), "wifiBars": int(min: 0, max: 3),
                    "cellularBars": int(min: 0, max: 4),
                ], required: ["action"]),
            ro("orchestrator_capabilities", ["search": str("Optional provider/model filter")]),
            schema(
                "delegate_task",
                [
                    "task": str("Objective, constraints, expected output"),
                    "context": str("Shared background for tasks"),
                    "tasks": arr(
                        obj(
                            [
                                "task": s, "title": s, "role": s,
                                "target": obj(["provider": s, "model": s, "effort": s, "mac": s, "workspace": s]),
                                "isolation": iso,
                            ], required: ["task"]),
                        "Up to \(AgentDelegationLimits.maxActiveSubagents) parallel subagents"),
                    "target": obj(["provider": s, "model": s, "effort": s, "mac": s, "workspace": s]),
                    "title": s, "role": s, "isolation": iso,
                    "mode": en(["async", "wait"]), "timeoutMs": int(min: 1_000, max: 45_000),
                ]),
            ro("task_status", ["taskId": s], required: ["taskId"]),
            schema("task_cancel", ["taskId": s], required: ["taskId"], destructive: true),
            schema(
                "thread",
                [
                    "action": en(["list", "read", "send", "launch"]),
                    "threadId": s, "mac": s, "query": s, "includeSubagents": f,
                    "limit": int(min: 1, max: 100), "maxTurns": int(min: 1, max: 50),
                    "message": s, "title": s, "folder": s, "provider": s, "model": s, "effort": s,
                    "isolation": iso, "mode": en(["auto", "queue", "steer"], "auto"),
                ], required: ["action"]),
            schema(
                "watch",
                [
                    "action": en(["start", "list", "stop", "pr_watch", "pr_unwatch", "pr_list"]),
                    "id": s, "title": s, "command": s, "folder": s, "downloadId": s,
                    "timeoutSeconds": int(3_600, min: 1, max: 86_400),
                    "repository": str("owner/repo"), "prNumber": int(min: 1),
                    "until": en(["checksAndReviews", "merged"], "checksAndReviews"),
                ], required: ["action"]),
            schema(
                "schedule_task",
                [
                    "action": en(["list", "create", "update", "pause", "resume", "delete", "run_now"]),
                    "id": s, "title": s, "prompt": s,
                    "scheduleType": en(["interval", "fixed_time", "once", "webhook"]), "everySeconds": int(min: 60),
                    "gateCommand": s, "gateTimeoutSeconds": int(30, min: 1, max: 120), "skipIfBusy": f,
                    "notifyOnlyIfActionNeeded": f,
                    "signature": obj(
                        ["header": s, "encoding": en(["hex", "base64"]), "prefix": s, "secret": s, "secretRef": s],
                        required: ["header"]),
                    "filters": arr(
                        obj(
                            [
                                "path": s, "op": en(["equals", "notEquals", "startsWith", "in", "exists"]),
                                "value": s, "values": arr(s),
                            ], required: ["path", "op"])),
                    "dedupe": obj([
                        "replayKey": s, "coalesceKey": s, "coalesceWindowSeconds": int(120, min: 10, max: 3600),
                    ]),
                    "maxDeliveryAgeMinutes": int(min: 1, max: 1440),
                    "hour": int(min: 0, max: 23), "minute": int(min: 0, max: 59), "weekdays": arr(int(min: 1, max: 7)),
                    "runAt": str("ISO-8601"), "enabled": b, "freshSession": t,
                    "sendMode": en(["queue", "auto"], "queue"), "provider": s, "model": s, "effort": s,
                    "workspacePath": s,
                ], required: ["action"]),
            schema(
                "memory",
                [
                    "action": en(["recall", "search", "read", "remember", "forget"], "recall"),
                    "query": s, "sources": arr(en(RecallHit.Source.allCases.map(\.rawValue))), "limit": int(10),
                    "id": s, "path": s, "offset": z, "maxChars": int(min: 1),
                    "text": s, "host": s,
                    "kind": en(["preference", "convention", "fact", "playbook", "note", "rule"]), "sourceURL": s,
                ]),
            ro(
                "activity",
                [
                    "action": en(["recent", "search", "read"], "recent"),
                    "query": s, "sinceHours": n, "app": s, "limit": int(min: 1, max: 200),
                    "kind": en(ContextCaptureKind.allCases.map(\.rawValue)),
                    "mode": en(ActivityReadMode.all.map(\.name), ActivityReadMode.compact.name),
                    "before": ["anyOf": [s, n]],
                    "revisionId": int(min: 1), "offset": int(0, min: 0), "maxChars": int(8_000, min: 1, max: 24_000),
                ]),
            requestSecretTool,
            askQuestionTool,
            ro(visualsGuideToolName, additional: false),
            ro(
                "ohm_diagnose",
                [
                    "scope": en(
                        [
                            "all", "site", "adblock", "settings", "harnesses", "permissions",
                            "sync", "extensions", "logs", "bug_report",
                        ], "all"),
                    "tabID": s, "testURL": s, "initiator": s,
                    "resourceType": en(
                        [
                            "document", "subdocument", "script", "stylesheet", "image", "font",
                            "media", "xmlhttprequest", "websocket", "ping", "object", "other",
                        ], "document"),
                    "settingQuery": s, "symptom": s, "reloadToCapture": bool(false),
                ]),
            schema(
                "ohm_repair",
                [
                    "action": en(["apply", "undo"], "apply"),
                    "proposalID": s, "repairID": s,
                ]),
        ]
    }()

    /// Browser helpers exposed only as functions inside `browser_repl` (and peer Device Link RPCs where allowed).
    /// Never listed in `allTools` or accepted as top-level MCP tools.
    public static let replOnlyTools: [AgentToolDefinition] = {
        let (s, n, i, t, f) = (str(), num(), int(), bool(true), bool(false))
        return [
            schema("browser_focus", required: ["tabID"], additional: false, tab: true, idempotent: true),
            ro("browser_transcript", ["language": s, "offset": int(min: 0), "maxChars": int(min: 1_000)], tab: true),
            ro(
                "browser_media",
                [
                    "aroundSeconds": n, "windowSeconds": int(60, min: 10, max: 600), "includeFrame": t,
                    "storyboardFrames": int(4, min: 1, max: 9), "language": s,
                    "maxChars": int(6_000, min: 500, max: 24_000),
                ], tab: true),
            schema("browser_copy", ["url": s, "returnSnapshot": t, "returnRead": f], tab: true),
            schema(
                "browser_batch", ["actions": arr(obj(browserActFields(), required: ["action"]))],
                required: ["actions"], tab: true),
            schema(
                "browser_menu",
                [
                    "do": s, "times": int(1), "query": s, "offset": i, "limit": int(50),
                    "list": en(["commands", "downloads", "history", "saved"]),
                ], tab: true),
            schema(
                "browser_evaluate", ["query": s, "expression": s, "world": en(["agent", "page"], "agent")], tab: true),
            ro("browser_console", ["level": s, "limit": int(50), "clear": f], tab: true),
            ro(
                "browser_network",
                ["urlContains": s, "status": i, "statusMin": i, "limit": int(20), "verbose": f, "clear": f],
                tab: true),
            ro("browser_inspect", ["ref": s, "selector": s, "x": n, "y": n], tab: true),
            schema(
                "browser_spaces",
                [
                    "space": s, "name": s, "symbol": s, "color": en(["indigo", "orange", "teal", "rose"]),
                    "pages": arr(
                        obj(
                            [
                                "url": s, "as": en(["pinned", "saved", "open"], "pinned"),
                                "folder": s, "title": s,
                            ], required: ["url"])),
                    "chat": obj(["folder": s, "message": s]), "note": s, "sharesSignIns": t,
                ], idempotent: true),
            schema(
                "browser_adblock",
                [
                    "action": en(
                        [
                            "status", "rule", "remove_rule", "on", "off", "add", "enable", "disable", "remove",
                            "update", "pause", "resume",
                        ], "status"),
                    "values": arr(s),
                ], idempotent: true),
            schema("vault_new_password", ["account": s], tab: true),
        ]
    }()
    public static let replOnlyToolNames: Set<String> = Set(replOnlyTools.map(\.name))

    /// Workspace tools exist only for models without a shell (and `OhmWorkspaceService` unit tests).
    public static let workspaceTools: [AgentToolDefinition] = {
        let (s, n, b, i) = (str(), num(), bool(), int())
        return [
            schema("workspace_create", ["name": s], required: ["name"]),
            ro(
                "workspace_locate",
                [
                    "query": s, "explicitPath": s, "gitRemote": s, "branch": s, "filename": s,
                    "chooseFolderIfMissing": b,
                ]),
            ro("workspace_list", ["path": s, "candidatePath": s, "maxEntries": i]),
            ro("workspace_read", ["path": s, "candidatePath": s, "startLine": i, "endLine": i], required: ["path"]),
            schema(
                "workspace_write",
                ["path": s, "content": s, "oldText": s, "newText": s, "candidatePath": s, "expectedSha256": s],
                required: ["path"]),
            schema(
                "workspace_run", ["command": s, "candidatePath": s, "timeoutSeconds": n],
                required: ["command"], destructive: true),
        ]
    }()
    public static let workspaceToolNames: Set<String> = Set(workspaceTools.map(\.name))
    public static let orchestrationToolNames: Set<String> = [
        "orchestrator_capabilities", "delegate_task", "task_status", "task_cancel",
        "thread", "watch", "schedule_task",
    ]
    /// Internal self-inspection and self-healing tools. Only Ohm's own Ask harnesses get them, never external MCP clients.
    public static let selfHealToolNames: Set<String> = ["ohm_diagnose", "ohm_repair"]
    public static let eagerToolOrder: [String] = [
        "browser_tabs", "browser_open", "browser_snapshot", "browser_act", "browser_read",
        "browser_fetch", "browser_search", "browser_repl", toolSearchToolName, toolCallToolName,
        "delegate_task", "orchestrator_capabilities", "task_status",
    ]
    public static let eagerToolNames: Set<String> = Set(eagerToolOrder)
    public static let eagerTools: [AgentToolDefinition] = {
        let byName = Dictionary(uniqueKeysWithValues: allTools.map { ($0.name, $0) })
        return eagerToolOrder.compactMap { byName[$0] }
    }()
    public static let deferredToolNames: Set<String> = Set(allTools.map(\.name)).subtracting(eagerToolNames)
    public static let askMCPToolNames: Set<String> = Set(allTools.map(\.name))
    public static let askMCPTools: [AgentToolDefinition] = allTools
    /// External MCP agents have no chat to ask or draw in and no Ask orchestration or self-heal host.
    public static let mcpToolNames: Set<String> =
        askMCPToolNames
        .subtracting(orchestrationToolNames)
        .subtracting(selfHealToolNames)
        .subtracting([askQuestionToolName, visualsGuideToolName])
    public static let mcpTools: [AgentToolDefinition] = allTools.filter { mcpToolNames.contains($0.name) }
    /// Accepted keys for strict `browser_*` argument validation (including internal/legacy aliases).
    fileprivate static let validBrowserArguments: [String: Set<String>] = {
        var map: [String: Set<String>] = [:]
        for def in (allTools + replOnlyTools) where def.name.hasPrefix("browser_") {
            guard let schema = OhmJSON.parseObject(def.inputSchemaJSON),
                let props = schema["properties"] as? [String: Any]
            else { continue }
            var keys = Set(props.keys)
            if keys.contains("tabID") { keys.formUnion(["tabId", "tab_id"]) }
            map[def.name] = keys
        }
        map["browser_snapshot", default: []].insert("includeRefs")
        map["browser_act", default: []].formUnion(["path", "mimeType"])
        map["browser_console", default: []].insert("clear")
        map["browser_network", default: []].formUnion(["statusMin", "clear"])
        return map
    }()
}

// MARK: - Policy-Enforcing Tool Dispatcher

/// Single policy choke point routing all tool calls from every harness, REPL, and CLI/MCP client.
public actor AgentToolDispatcher {
    // MARK: - Static Variables

    private static let tabsOpenedAtOnce = 8
    private static let scriptEvaluationGate = "browser_evaluate_script"
    private static let computerControlGate = "computer_control"
    private static let spaceSetupGate = "browser_spaces setup"
    private static let adBlockerGate = "browser_adblock change"
    private static let outlineChars = 16_000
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
    private let contextStore: ContextBlockStore
    public let artifactsDirectory: URL
    public let picturesDirectory: URL?
    public let workspaceService: OhmWorkspaceService
    public let browserToolTimeout: Duration
    /// Set when another device's calls come here.
    private let remote: AgentRemoteServing?
    private let ownPack: AskPack?
    public nonisolated var pack: AskPack { ownPack ?? .current }
    public private(set) var allowedToolNames: Set<String>?
    public private(set) var attachedTabID: UUID?
    public private(set) var attachedTabIDs: Set<UUID> = []
    private var pickedTabID: UUID?
    private var usedTab: (id: UUID, isThisTurn: Bool)?
    private var outlinedTabID: UUID?
    /// The tabs of other Macs the person attached to the chat.
    public private(set) var peerTabs = AgentPeerTabs()
    public private(set) var hiddenCopyIDs: Set<UUID> = []
    private var copyGeneration = 0
    public private(set) var drivingSessionGeneration: UInt64 = 0
    public var replEvaluator: (@Sendable (String, AgentPolicyContext, TimeInterval?) async throws -> String)?
    public var orchestrationHost: (any AgentOrchestrationHost)?
    public var secretPromptHandler: SecretPromptHandler?
    public private(set) var questionHandler: UserQuestionHandler?
    public let secretVault: EphemeralSecretVault
    private var ownedDeviceController: OhmDeviceController?
    private let ownedScheduledTaskStore: OhmScheduledTaskStore?
    private var scheduledTaskStoreProvider: (@Sendable () async -> OhmScheduledTaskStore?)?
    private var watcherThreadID: UUID?
    private var pullRequestWatcherProvider: (@Sendable () async -> OhmPullRequestWatcher?)?
    private var backgroundCommandWatcherProvider: (@Sendable () async -> OhmBackgroundCommandWatcher?)?
    private var downloadWatchHostProvider: (@Sendable () async -> (any AgentDownloadWatchHost)?)?
    private var onDeviceOpened: (@Sendable (String) async -> Void)?
    private var isTabOwnedByOtherAgent: (@Sendable (UUID) async -> Bool)?
    private var allowsUnthreadedScheduleAccess = false
    private var scheduleSpaces: (@Sendable () async -> Set<UUID>)?
    public private(set) var drivingSession = DrivingSession()
    public private(set) var scopeTaintGate = ScopeTaintGate()
    public private(set) var dispatchGrantGate = DispatchGrantGate()
    public nonisolated let personWait = PersonWait()

    private var inScopeOrigins: Set<String> = []
    private var approvedOrigins: Set<String> = []
    private var approvedTextRoutes: Set<TextRoute> = []
    private var personRequest: String?
    private var grantedTabIDs: Set<UUID> = []
    private var signedInText = SignedInTextLedger()
    private var credentialedOrigins: [String] = []
    /// Single-use repair proposals issued by `ohm_diagnose` in this turn, cleared on every new run.
    private var issuedRepairProposals: [String: AgentRepairProposal] = [:]
    private var lastReadOrigin: String?
    private var readAddresses: [UUID: String] = [:]
    private var latestRefsByTabID: [UUID: [PageRef]] = [:]
    private var latestGenerationByTabID: [UUID: Int] = [:]
    private var latestTreeByTabID: [UUID: String] = [:]
    /// How each tab was last outlined. An outline after an action is taken the same way, so refs keep their numbers.
    private var latestInteractiveOnlyByTabID: [UUID: Bool] = [:]
    private var computerUse = ComputerUseSession()
    private var onComputerStopped: (@Sendable () async -> Void)?

    // MARK: - Initializers

    public init(
        bridge: (any OhmBrowserBridge)? = nil, memoryVault: MemoryVault? = nil,
        artifactsDirectory: URL = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ohm-artifacts", isDirectory: true),
        picturesDirectory: URL? = nil, workspaceService: OhmWorkspaceService? = nil,
        allowedToolNames: Set<String>? = nil, pack: AskPack? = nil, secretVault: EphemeralSecretVault? = nil,
        deviceController: OhmDeviceController? = nil, scheduledTaskStore: OhmScheduledTaskStore? = nil,
        remote: AgentRemoteServing? = nil, contextStore: ContextBlockStore = .shared,
        browserToolTimeout: Duration = .seconds(30)
    ) {
        self.contextStore = contextStore
        self.remote = remote
        self.browserToolTimeout = browserToolTimeout
        (self.bridge, self.memoryVault, self.artifactsDirectory, self.picturesDirectory) = (
            bridge, memoryVault, artifactsDirectory, picturesDirectory
        )
        (self.workspaceService, self.allowedToolNames, self.ownPack, self.secretVault) = (
            workspaceService ?? OhmWorkspaceService(), allowedToolNames, pack, secretVault ?? EphemeralSecretVault()
        )
        (self.ownedDeviceController, self.ownedScheduledTaskStore) = (deviceController, scheduledTaskStore)
    }
    public func setOnDeviceOpened(_ handler: (@Sendable (String) async -> Void)?) { onDeviceOpened = handler }
    public typealias SearchRunner =
        @Sendable (
            _ queries: [String], _ limit: Int, _ fetchTop: Int, _ grep: String?, _ maxChars: Int
        ) async -> [BrowserFetchService.SearchResponse]
    private var searchRunner: SearchRunner = { queries, limit, fetchTop, grep, maxChars in
        await BrowserFetchService.searchMany(
            queries: queries, limit: limit, fetchTop: fetchTop, grep: grep, maxChars: maxChars)
    }
    public func setSearchRunner(_ runner: SearchRunner?) {
        searchRunner =
            runner ?? { queries, limit, fetchTop, grep, maxChars in
                await BrowserFetchService.searchMany(
                    queries: queries, limit: limit, fetchTop: fetchTop, grep: grep, maxChars: maxChars)
            }
    }
    public func setOtherAgentTabCheck(_ check: (@Sendable (UUID) async -> Bool)?) { isTabOwnedByOtherAgent = check }
    public func setAllowsUnthreadedScheduleAccess(_ allowed: Bool, spaces: (@Sendable () async -> Set<UUID>)? = nil) {
        allowsUnthreadedScheduleAccess = allowed
        scheduleSpaces = spaces
    }
    public func setScheduledTaskStoreProvider(_ provider: (@Sendable () async -> OhmScheduledTaskStore?)?) {
        scheduledTaskStoreProvider = provider
    }
    public func setReactiveWatcherProviders(
        threadID: UUID,
        pullRequestWatcher: (@Sendable () async -> OhmPullRequestWatcher?)?,
        backgroundCommandWatcher: (@Sendable () async -> OhmBackgroundCommandWatcher?)? = nil,
        downloadWatchHost: (@Sendable () async -> (any AgentDownloadWatchHost)?)? = nil
    ) {
        watcherThreadID = threadID
        pullRequestWatcherProvider = pullRequestWatcher
        backgroundCommandWatcherProvider = backgroundCommandWatcher
        downloadWatchHostProvider = downloadWatchHost
    }
    private func resolvedDeviceController() -> OhmDeviceController { ownedDeviceController ?? .shared }
    private func resolvedScheduledTaskStore() async throws -> OhmScheduledTaskStore {
        if let existing = ownedScheduledTaskStore { return existing }
        guard let provided = await scheduledTaskStoreProvider?() else {
            throw Self.blocked("Scheduling is unavailable.")
        }
        return provided
    }
    public func restrictTools(to allowed: Set<String>?) {
        allowedToolNames = allowedToolNames.flatMap { e in allowed.map { e.intersection($0) } } ?? allowed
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
    public func stopComputerUse() { computerUse.stop() }
    public func setOnComputerStopped(_ action: @escaping @Sendable () async -> Void) { onComputerStopped = action }
    public func endComputerUse() async {
        guard computerUse.isInUse else { return }
        computerUse.end()
        await bridge?.endComputerUse(chatID: computerUse.chatID)
    }
    public func invalidatePendingGrantsOnMutation() { dispatchGrantGate.invalidateOnMutation() }
    public func resetScopeForNewRun(
        isPrivate: Bool = false, personWords: String = "", personRequest: String? = nil, attachedTabs: Set<UUID> = []
    ) {
        (self.personRequest, grantedTabIDs, lastReadOrigin) = (
            personRequest, attachedTabs, nil
        )
        inScopeOrigins.removeAll()
        approvedOrigins.removeAll()
        approvedTextRoutes.removeAll()
        credentialedOrigins.removeAll()
        signedInText.begin(personWords: personWords)
        computerUse.beginTask()
        issuedRepairProposals.removeAll()
        scopeTaintGate = ScopeTaintGate()
        let count = isPrivate ? 0 : (attachedTabIDs.isEmpty ? (attachedTabID == nil ? 0 : 1) : attachedTabIDs.count)
        scopeTaintGate.configure(attachedTabs: count, isPrivate: isPrivate)
    }
    public func setAttachedTabID(_ id: UUID?) {
        (attachedTabID, pickedTabID) = (id, id)
        if let id { attachedTabIDs.insert(id) } else { attachedTabIDs.removeAll() }
        invalidatePendingGrantsOnMutation()
    }
    public func setAttachedTabID(_ id: UUID?, ifAuthorized: @Sendable () -> Bool) -> Bool {
        guard ifAuthorized() else { return false }
        setAttachedTabID(id)
        return true
    }
    public func replaceAttachedTab(_ id: UUID?, with others: [UUID] = [], isShown: Bool = true) {
        (attachedTabID, pickedTabID, outlinedTabID) = (id, nil, nil)
        usedTab = (isShown ? id : usedTab?.id ?? id).map { ($0, false) }
        attachedTabIDs = Set([id].compactMap { $0 } + others)
        inScopeOrigins.removeAll()
        invalidatePendingGrantsOnMutation()
    }
    /// Gives the turn the tabs of other Macs it may use, after `resetScopeForNewRun`. What the agent was given of them
    /// counts as read from a signed-in page.
    public func setPeerTabs(_ tabs: AgentPeerTabs) {
        let earlier = peerTabs
        peerTabs = tabs
        peerTabs.keepOpened(from: earlier)
        for tab in peerTabs.tabs {
            guard let origin = Self.strictCanonicalOrigin(forURLString: tab.address) else { continue }
            inScopeOrigins.insert(origin)
            guard let excerpt = tab.excerpt else { continue }
            recordReadOrigin(origin)
            recordText(excerpt, url: tab.address, isSignedIn: true, links: [])
        }
    }
    public func setREPLEvaluator(
        _ evaluator: (@Sendable (String, AgentPolicyContext, TimeInterval?) async throws -> String)?
    ) {
        replEvaluator = evaluator
    }
    public func setREPLEvaluator(_ evaluator: (@Sendable (String, AgentPolicyContext) async throws -> String)?) {
        if let evaluator {
            replEvaluator = { code, context, _ in try await evaluator(code, context) }
        } else {
            replEvaluator = nil
        }
    }
    public func setOrchestrationHost(_ host: (any AgentOrchestrationHost)?) { orchestrationHost = host }
    public func setSecretPromptHandler(_ handler: SecretPromptHandler?) { secretPromptHandler = handler }
    public func setQuestionHandler(_ handler: UserQuestionHandler?) { questionHandler = handler }
    public func cleanupSecrets() async { await secretVault.cleanup() }

    // MARK: - Actions - Dispatch

    /// The tabs one call was let into.
    private final class ReachedTabs: Sendable {
        let ids = Mutex<Set<UUID>>([])
    }
    @TaskLocal private static var reachedTabs: ReachedTabs?

    private static let localBatchReadMaxBytes = 24_000

    private static let replHelperSnippets: [String: String] = [
        "browser_evaluate": #"browser_repl({code: "return await evaluate('...')"})"#,
        "browser_console": #"browser_repl({code: "return await console()"})"#,
        "browser_network": #"browser_repl({code: "return await network()"})"#,
        "browser_inspect": #"browser_repl({code: "return await inspect({selector: '...'})"})"#,
        "browser_transcript": #"browser_repl({code: "return await transcript()"})"#,
        "browser_media": #"browser_repl({code: "return await media()"})"#,
        "browser_copy": #"browser_repl({code: "return await copy()"})"#,
        "browser_batch": #"browser_repl({code: "return await batch([...])"})"#,
        "browser_menu": #"browser_repl({code: "return await menu({list: 'commands'})"})"#,
        "browser_focus": #"browser_repl({code: "return await tabs.focus(tabID)"})"#,
        "browser_spaces": #"browser_repl({code: "return await spaces()"})"#,
        "browser_adblock": #"browser_repl({code: "return await adblock({action: 'status'})"})"#,
        "vault_new_password": #"browser_repl({code: "return await vault.newPassword()"})"#,
    ]

    private static let toolNameAliases: [String: String] = [
        "browser_capture": "browser_screenshot",
        "browser_snap": "browser_snapshot",
        "browser_click": "browser_act",
        "browser_type": "browser_act",
        "browser_fill": "browser_act",
        "browser_press": "browser_act",
        "browser_scroll": "browser_act",
        "browser_goto": "browser_navigate",
        "browser_reload": "browser_navigate",
        "browser_back": "browser_navigate",
        "browser_forward": "browser_navigate",
        "browser_pdf": "browser_screenshot",
        "browser_handoff": "browser_show",
        "browser_captcha": "browser_show",
        "browser_signin": "browser_login",
        "browser_passkey": "browser_login",
        "browser_js": "browser_repl",
        "browser_eval": "browser_repl",
        "screenshot": "browser_screenshot",
        "snapshot": "browser_snapshot",
        "navigate": "browser_navigate",
        "login": "browser_login",
        "search": "browser_search",
        "fetch": "browser_fetch",
        "read": "browser_read",
        "open": "browser_open",
        "close": "browser_close",
        "tabs": "browser_tabs",
        "repl": "browser_repl",
        "mac": "computer",
        "simulator": "device",
        "memory_search": "memory",
        "memory_recall": "memory",
        "memory_read": "memory",
        "memory_remember": "memory",
        "memory_forget": "memory",
        "activity_recent": "activity",
        "activity_search": "activity",
        "activity_read": "activity",
    ]

    private static func editDistance(_ a: String, _ b: String) -> Int {
        let lhs = Array(a.lowercased())
        let rhs = Array(b.lowercased())
        if lhs.isEmpty { return rhs.count }
        if rhs.isEmpty { return lhs.count }
        var prev = Array(0...rhs.count)
        var curr = Array(repeating: 0, count: rhs.count + 1)
        for (i, lc) in lhs.enumerated() {
            curr[0] = i + 1
            for (j, rc) in rhs.enumerated() {
                curr[j + 1] = min(prev[j + 1] + 1, curr[j] + 1, prev[j] + (lc == rc ? 0 : 1))
            }
            swap(&prev, &curr)
        }
        return prev[rhs.count]
    }

    static func unknownToolHint(
        for name: String, allowedToolNames: Set<String>?, allowInternalAskTools: Bool,
        isPrivateSpace: Bool = false, isReadOnlyMode: Bool = false
    ) -> String? {
        if let snippet = replHelperSnippets[name],
            allowedToolNames?.contains("browser_repl") ?? true
        {
            return "\(name) runs inside browser_repl. Use: \(snippet)"
        }
        let eligible = AgentToolCatalog.allTools.map(\.name).filter { candidate in
            guard allowedToolNames?.contains(candidate) ?? true else { return false }
            if AgentToolCatalog.selfHealToolNames.contains(candidate) {
                guard allowInternalAskTools, !isPrivateSpace else { return false }
                if candidate == "ohm_repair", isReadOnlyMode { return false }
            }
            return true
        }
        let eligibleSet = Set(eligible)
        let lower = name.lowercased()
        if let mapped = toolNameAliases[lower], eligibleSet.contains(mapped) {
            let callHint =
                AgentToolCatalog.eagerToolNames.contains(mapped)
                ? "\(mapped)(...)"
                : #"tool_call({name: "\#(mapped)", arguments: {}})"#
            return "Did you mean '\(mapped)'? Use \(callHint)."
        }
        var best: (name: String, dist: Int)?
        for candidate in eligible where candidate != name {
            let dist = editDistance(lower, candidate)
            let maxDist = max(2, min(4, candidate.count / 4))
            guard dist <= maxDist else { continue }
            if best == nil || dist < best!.dist {
                best = (candidate, dist)
            }
        }
        if let best {
            let callHint =
                AgentToolCatalog.eagerToolNames.contains(best.name)
                ? "\(best.name)(...)"
                : #"tool_call({name: "\#(best.name)", arguments: {}})"#
            return "Did you mean '\(best.name)'? Use \(callHint)."
        }
        return nil
    }

    private func ensureToolAllowed(_ name: String, context: AgentPolicyContext, viaREPL: Bool = false) throws {
        if AgentToolCatalog.selfHealToolNames.contains(name), !context.allowInternalAskTools {
            throw AgentDispatchError.blockedByPolicy(
                "Self-diagnosis and repair are only available inside Ohm Ask, not to external MCP clients.")
        }
        if AgentToolCatalog.replOnlyToolNames.contains(name) {
            let allowed =
                (viaREPL && (allowedToolNames?.contains("browser_repl") ?? true)
                    && !context.excludedToolNames.contains("browser_repl"))
                || allowedToolNames?.contains(name) == true
            guard allowed && !context.excludedToolNames.contains(name) else {
                let effectiveAllowed = allowedToolNames.map { $0.subtracting(context.excludedToolNames) }
                if !viaREPL,
                    let hint = Self.unknownToolHint(
                        for: name, allowedToolNames: effectiveAllowed,
                        allowInternalAskTools: context.allowInternalAskTools)
                {
                    throw AgentDispatchError.unknownTool("\(name). \(hint)")
                }
                throw AgentDispatchError.unknownTool(name)
            }
            return
        }
        if (allowedToolNames.map { !$0.contains(name) } ?? false) || context.excludedToolNames.contains(name) {
            let effectiveAllowed = allowedToolNames.map { $0.subtracting(context.excludedToolNames) }
            if let hint = Self.unknownToolHint(
                for: name, allowedToolNames: effectiveAllowed,
                allowInternalAskTools: context.allowInternalAskTools)
            {
                throw AgentDispatchError.unknownTool("\(name). \(hint)")
            }
            throw AgentDispatchError.unknownTool(name)
        }
    }
    private func errorResult(
        callID: String, toolName: String, error: any Error, source: String? = nil
    ) -> AgentToolResult {
        let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        return AgentToolResult(
            callID: callID, toolName: toolName, isError: true,
            contentJSON: Self.naming(source, in: Self.json(["error": message])), source: source)
    }
    /// Dispatches a browser helper call made from `browser_repl` through the exact same policy gates.
    public func dispatchFromREPL(
        _ call: AgentToolCall, context: AgentPolicyContext = AgentPolicyContext()
    ) async -> AgentToolResult {
        await dispatch(call, context: context, viaREPL: true)
    }
    public func dispatch(
        _ call: AgentToolCall, context: AgentPolicyContext = AgentPolicyContext()
    ) async -> AgentToolResult {
        await dispatch(call, context: context, viaREPL: false)
    }
    private static func browserCallLimit(
        _ name: String, args: [String: Any], base: Duration
    ) -> Duration? {
        guard (name.hasPrefix("browser_") && name != "browser_repl") || name == "vault_new_password" else { return nil }
        if name == "browser_batch" || name == "browser_media" || name == "browser_fetch"
            || (name == "browser_open" && args["urls"] != nil)
            || (name == "browser_read" && args["tabIDs"] != nil)
            || (name == "browser_screenshot" && flag("fullPage", args))
            || (name == "browser_act" && str("action", args)?.lowercased() == "upload")
        {
            return base * 3
        }
        return base
    }
    private func dispatch(
        _ call: AgentToolCall, context: AgentPolicyContext, viaREPL: Bool
    ) async -> AgentToolResult {
        let effectiveName = call.name
        do {
            try ensureToolAllowed(effectiveName, context: context, viaREPL: viaREPL)
            let args = try decodeArguments(call.argumentsJSON)
            if effectiveName == AgentToolCatalog.toolCallToolName {
                guard let innerName = Self.optionalTrimmed(Self.str("name", args)), !innerName.isEmpty else {
                    throw Self.invalid("tool_call requires a non-empty 'name'.")
                }
                guard innerName != AgentToolCatalog.toolCallToolName else {
                    throw Self.invalid("Nested tool_call is not allowed.")
                }
                guard AgentToolCatalog.askMCPToolNames.contains(innerName) else {
                    let effectiveAllowed = allowedToolNames.map { $0.subtracting(context.excludedToolNames) }
                    let mode = await context.currentPermissions().mode
                    if let hint = Self.unknownToolHint(
                        for: innerName, allowedToolNames: effectiveAllowed,
                        allowInternalAskTools: context.allowInternalAskTools,
                        isPrivateSpace: context.isPrivateSpace, isReadOnlyMode: mode == .look)
                    {
                        throw AgentDispatchError.unknownTool("\(innerName). \(hint)")
                    }
                    throw AgentDispatchError.unknownTool(innerName)
                }
                if AgentToolCatalog.selfHealToolNames.contains(innerName), !context.allowInternalAskTools {
                    throw AgentDispatchError.unknownTool(innerName)
                }
                let innerArgs: [String: Any]
                if let rawArgs = args["arguments"], !(rawArgs is NSNull) {
                    guard let obj = rawArgs as? [String: Any] else {
                        throw Self.invalid("tool_call 'arguments' must be a JSON object.")
                    }
                    innerArgs = obj
                } else {
                    innerArgs = [:]
                }
                return await dispatch(
                    AgentToolCall(id: call.id, name: innerName, argumentsJSON: Self.json(innerArgs)),
                    context: context, viaREPL: false)
            }
            try Self.validateBrowserArguments(toolName: effectiveName, args: args)
            try enforceTrustDial(toolName: effectiveName, mode: await context.currentPermissions().mode, args: args)
            let body: @Sendable () async throws -> AgentToolResult = {
                try await self.runDispatchedTool(
                    effectiveName: effectiveName, argumentsJSON: call.argumentsJSON, callID: call.id, context: context)
            }
            if let limit = Self.browserCallLimit(effectiveName, args: args, base: browserToolTimeout) {
                return try await AgentToolDeadline.run(limit: limit, body)
            }
            return try await body()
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
                    let address = await remote?.address(urlString) ?? urlString
                    if !address.isEmpty { pausePayload["url"] = address }
                }
            }
            return AgentToolResult(
                callID: call.id, toolName: effectiveName, isError: true, contentJSON: Self.json(pausePayload))
        } catch { return errorResult(callID: call.id, toolName: effectiveName, error: error) }
    }

    private func runDispatchedTool(
        effectiveName: String, argumentsJSON: String, callID: String, context: AgentPolicyContext
    ) async throws -> AgentToolResult {
        await configureScopeTaintGate(context: context)
        try enforcePrivateSpaceReadGate(for: effectiveName, context: context)
        try enforceComputerUseGate(for: effectiveName, context: context)
        let args = try decodeArguments(argumentsJSON)
        try await enforceDrivingSession(for: effectiveName, context: context)
        if let macName = Self.optionalNonEmpty(Self.str("mac", args)),
            Self.peerMacBrowserTools.contains(effectiveName)
        {
            return try await runOnNamedMac(
                macName, tool: effectiveName, args: args, callID: callID, context: context)
        }
        if let route = try peerTabs.route(effectiveName, args, outlinedID: outlinedTabID) {
            return try await runOnPeer(route, as: effectiveName, callID: callID, context: context)
        }
        let reached = ReachedTabs()
        let outcome: Result<String, any Error>
        do {
            let answer = try await Self.$reachedTabs.withValue(reached) {
                try await executeTool(name: effectiveName, args: args, context: context)
            }
            // A picture names no address, and is large to take apart.
            outcome = .success(
                effectiveName == "browser_screenshot" ? answer : await remote?.prepared(answer) ?? answer)
        } catch { outcome = .failure(error) }
        // What a call read of a page the person took out meanwhile stays here, a failed one's account included.
        let tabIDs = reached.ids.withLock { $0 }
        for tabID in tabIDs { try await refuseTakenOut(tabID) }
        let source = tabIDs.count == 1 ? await describeSource(tabIDs.first) : nil
        do {
            let answer = try outcome.get()
            // Naming a tab of this Mac, or showing one it opened, turns to it.
            if Self.rawTabID(args) != nil || effectiveName == "browser_open" && !Self.flag("background", args, true) {
                peerTabs.turnToThisMac()
            }
            return AgentToolResult(
                callID: callID, toolName: effectiveName, isError: false,
                contentJSON: Self.naming(source, in: answer), source: source)
        } catch let error where !(error is AgentDispatchError || error is RichToolError) {
            return errorResult(callID: callID, toolName: effectiveName, error: error, source: source)
        }
    }
    /// The tab `id` by its title, address and ID, so an agent notices when an answer is another page's than it thinks.
    private static func trimmed(_ s: String?) -> String {
        s?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
    private func visibleTabs(on bridge: any OhmBrowserBridge) async -> [AgentTabSummary] {
        await bridge.listTabs(includePrivate: false).filter { !$0.isPrivate && isServed($0) }
    }
    /// Whether this caller may know of `tab`: another device only of the person's, with an address to share.
    private func isServed(_ tab: AgentTabSummary) -> Bool { remote == nil || tab.preparedForSharing() != nil }
    /// The address of `tab` this caller may see.
    private func servedAddress(of tab: AgentTabSummary) -> String {
        remote == nil ? tab.urlString : tab.preparedForSharing()?.urlString ?? ""
    }
    private func describeSource(_ id: UUID?) async -> String? {
        guard let id, let bridge, let tab = await visibleTabs(on: bridge).first(where: { $0.id == id }) else {
            return nil
        }
        return "“\(tab.customTitle ?? tab.title)” \(servedAddress(of: tab)) [tabID: \(id.uuidString)]"
    }

    /// The JSON object `answer` with the tab it is about first.
    private static func naming(_ source: String?, as key: String = "tab", in answer: String) -> String {
        guard let source, answer.hasPrefix("{"), answer != "{}" else { return answer }
        return "\(Self.json([key: source]).dropLast()),\(answer.dropFirst())"
    }
    private func picturesFolder() -> URL { picturesDirectory ?? artifactsDirectory.appending(path: "pictures") }
    private static func imagePayload(
        idKey: String, id: String, data: Data, format: ScreenshotFormat, extra: [String: Any] = [:]
    ) -> [String: Any] {
        var out: [String: Any] = [
            idKey: id, "byteCount": data.count, "mimeType": format.mimeType,
            format == .jpeg ? "base64JPEG" : "base64PNG": data.base64EncodedString(),
        ]
        out.merge(extra) { $1 }
        return out
    }
    private func executeTool(name: String, args: [String: Any], context: AgentPolicyContext) async throws -> String {
        switch name {
        case "browser_tabs":
            let bridge = try requireBridge()
            let tabs = await visibleTabs(on: bridge).filter { peerTabs[$0.id] == nil }
            let own = try encodeCodable(remote == nil ? tabs : tabs.compactMap { $0.preparedForSharing() })
            guard !peerTabs.tabs.isEmpty, !context.isPrivateSpace else { return own }
            let takenOut = await bridge.takenOutTabs()
            let theirs = peerTabs.tabs.filter { !takenOut.contains($0.id) }.map { tab in
                var entry: [String: Any] = [
                    "id": tab.id.uuidString, "title": tab.title, "urlString": tab.address,
                    "device": tab.macName, "isLive": tab.isLive,
                    "isAttached": true, "isUsedByDefault": tab.id == peerTabs.currentID,
                ]
                if tab.isLive { entry["mac"] = tab.macName }
                return Self.json(entry)
            }
            return "[" + (theirs + [String(own.dropFirst().dropLast())]).filter { !$0.isEmpty }.joined(separator: ",")
                + "]"
        case "browser_spaces":
            let bridge = try requireBridge()
            return args.contains(where: { $0.key != "intent" })
                ? try await executeSpaceSetup(args: args, bridge: bridge, context: context)
                : try encodeCodable(await bridge.listSpaces())
        case "browser_adblock":
            return try await executeAdBlocker(args: args, bridge: try requireBridge(), context: context)
        case "browser_search": return try await executeSearch(args: args, context: context)
        case "browser_fetch": return try await executeFetch(args: args, context: context)
        case "browser_open": return try await executeOpen(args: args, context: context)
        case "browser_close":
            let (bridge, tabID) = try await tabToUse(from: args, uses: context)
            let ok = await bridge.closeTab(id: tabID)
            if ok { forgetClosedTab(tabID) }
            return Self.json(["ok": ok, "tabID": tabID.uuidString])
        case "browser_focus":
            let (bridge, tabID) = try await tabToUse(from: args, uses: context)
            let ok = await bridge.focusTab(id: tabID)
            if ok { attachedTabID = tabID }
            return Self.json(["ok": ok, "tabID": tabID.uuidString])
        case "browser_login":
            guard !context.isPrivateSpace else { throw OhmVaultError.privateSpaceBlocked }
            let (bridge, tabID) = try await tabToUse(from: args, uses: context)
            return try await executeLogin(tabID: tabID, args: args, bridge: bridge, context: context)
        case "browser_navigate":
            let (bridge, tabID) = try await tabToUse(from: args, uses: context)
            let action = ((Self.str("action", args)) ?? "goto").lowercased()
            let rawEngine = Self.trimmed(Self.str("engine", args)).lowercased()
            if args["engine"] != nil {
                guard action == "reload" else {
                    throw Self.invalid("browser_navigate supports engine only with action 'reload'")
                }
                let compatibility: Bool
                switch rawEngine {
                case "compatibility", "chromium": compatibility = true
                case "default", "webkit": compatibility = false
                default: throw Self.invalid("Use 'chromium', 'webkit', 'compatibility' or 'default' for engine")
                }
                try await checkStillAllowed(name, context: context)
                let ok = await bridge.switchEngine(tabID: tabID, compatibility: compatibility)
                invalidatePendingGrantsOnMutation()
                if ok, let tab = await visibleTabs(on: bridge).first(where: { $0.id == tabID }) {
                    var payload: [String: Any] = [
                        "ok": true, "tabID": tab.id.uuidString, "title": tab.title,
                        "url": tab.urlString, "engine": rawEngine,
                    ]
                    await attachingNewErrors(&payload, tabID: tabID, bridge: bridge)
                    return Self.json(payload)
                }
                var payload: [String: Any] = ["ok": ok, "tabID": tabID.uuidString, "engine": rawEngine]
                await attachingNewErrors(&payload, tabID: tabID, bridge: bridge)
                return Self.json(payload)
            }
            let targetURL: URL?
            if action == "goto" {
                guard let url = Self.address(Self.str("url", args)) else {
                    throw Self.invalid("browser_navigate goto requires a valid 'url'")
                }
                try await authorizeOpening(url, toolName: "browser_navigate", context: context)
                targetURL = url
            } else {
                try await checkStillAllowed(name, context: context)
                targetURL = nil
            }
            let result = try await bridge.navigate(tabID: tabID, action: action, url: targetURL)
            invalidatePendingGrantsOnMutation()
            var payload = OhmJSON.object(result) as? [String: Any] ?? [:]
            await attachingNewErrors(&payload, tabID: tabID, bridge: bridge)
            return Self.json(payload)
        case "browser_snapshot":
            let (bridge, tabID) = try await tabToUse(from: args)
            let targetTab = await visibleTabs(on: bridge).first(where: { $0.id == tabID })
            if let targetTab, Self.isEmptyStartPage(targetTab.urlString) {
                throw Self.invalid(
                    "Tab \(tabID.uuidString) is on an empty Start Page (\(targetTab.urlString.isEmpty ? "about:blank" : targetTab.urlString)) with no loaded web document. Navigate with browser_navigate or open a URL with browser_open first."
                )
            }
            let snap = try await captureAndRecordSnapshot(
                tabID: tabID, interactiveOnly: Self.flag("interactiveOnly", args, true),
                showHidden: Self.flag("showHidden", args), selector: Self.str("selector", args),
                rootRef: Self.str("ref", args), bridge: bridge, context: context)
            return Self.json(
                part(
                    of: snap, from: max(0, Self.int("offset", args) ?? 0),
                    includeRefs: Self.flag("includeRefs", args)))
        case "browser_read":
            let bridge = try requireBridge()
            let asked = Self.readOptions(args)
            let options = try remote?.bounded(asked) ?? asked
            let grep = Self.optionalTrimmed(Self.str("grep", args))
            let maxLinks = Self.int("maxLinks", args).map { max(0, $0) }
            guard let rawIDs = args["tabIDs"] as? [String], !rawIDs.isEmpty else {
                return Self.json(
                    try await readOnePage(
                        from: args, options: options, maxLinks: maxLinks, grep: grep, bridge: bridge,
                        includeTabID: false, context: context))
            }
            let aggregateMaxBytes = remote?.maxBatchOutputBytes ?? Self.localBatchReadMaxBytes
            let perTabOptions: AgentPageReadOptions = {
                var o = options
                if remote == nil, o.maxChars == nil {
                    o.maxChars = max(1_000, (aggregateMaxBytes - 512) / max(1, rawIDs.count))
                }
                return o
            }()
            var outputs: [[String: Any]] = []
            var usedBytes = 0
            var budgetExhausted = false
            func appendEntry(_ entry: [String: Any]) {
                let entryBytes = Self.json(entry).utf8.count + (outputs.isEmpty ? 12 : 1)
                usedBytes += entryBytes
                outputs.append(entry)
            }
            for rawID in rawIDs {
                try Task.checkCancellation()
                if budgetExhausted || (!outputs.isEmpty && usedBytes >= aggregateMaxBytes) {
                    appendEntry(["tabID": rawID, "error": "Not read: this answer is full. Read it in another call."])
                    continue
                }
                guard let parsed = UUID(uuidString: rawID) else {
                    appendEntry(["tabID": rawID, "error": "Invalid tabID"])
                    continue
                }
                do {
                    let page = try await readOnePage(
                        from: ["tabID": parsed.uuidString], options: perTabOptions, maxLinks: maxLinks, grep: grep,
                        bridge: bridge, includeTabID: true, context: context)
                    let pageBytes = Self.json(page).utf8.count + (outputs.isEmpty ? 12 : 1)
                    guard usedBytes + pageBytes <= aggregateMaxBytes else {
                        budgetExhausted = true
                        appendEntry([
                            "tabID": rawID,
                            "error": "Left out: this answer is full. Read it alone, or with a smaller `maxChars`.",
                        ])
                        continue
                    }
                    usedBytes += pageBytes
                    outputs.append(page)
                } catch {
                    let bounded = String("\(error)".prefix(240))
                    appendEntry(["tabID": rawID, "error": bounded])
                }
            }
            return Self.json(["pages": outputs])
        case "browser_transcript": return try await executeTranscript(args: args)
        case "browser_media": return try await executeMedia(args: args, context: context)
        case "browser_copy": return try await executeCopy(args: args, context: context)
        case "browser_show": return try await executeShow(args: args, context: context)
        case "browser_act": return try await executeAct(args: args, context: context)
        case "browser_batch": return try await executeBatch(args: args, context: context)
        case "browser_menu": return try await executeMenu(args: args, context: context)
        case "browser_screenshot": return try await executeBrowserScreenshot(args: args, context: context)
        case "browser_evaluate": return try await executeEvaluate(name: name, args: args, context: context)
        case "browser_console": return try await executeConsole(args: args)
        case "browser_network": return try await executeNetwork(args: args)
        case "browser_inspect": return try await executeInspect(args: args)
        case "browser_repl":
            guard let replEvaluator else { throw AgentDispatchError.replUnavailable }
            return try await replEvaluator(try Self.req("code", args), context, Self.dbl("timeoutSeconds", args))
        case "computer": return try await runComputerAction(args: args, context: context)
        case "ohm_diagnose": return try await runOhmDiagnose(args: args, context: context)
        case "ohm_repair": return try await runOhmRepair(args: args, context: context)
        case "memory":
            return try await executeMemoryAction(args: args, context: context)
        case "activity":
            let action = (Self.str("action", args) ?? "recent").lowercased()
            let mapped: String
            switch action {
            case "recent": mapped = "activity_recent"
            case "search": mapped = "activity_search"
            case "read": mapped = "activity_read"
            default: throw Self.invalid("activity `action` must be recent, search, or read")
            }
            return try await executeActivity(name: mapped, args: args, context: context)
        case "workspace_create":
            return try encodeCodable(
                await workspaceService.create(name: try Self.req("name", args), context: context))
        case "workspace_locate":
            return try encodeCodable(
                try await workspaceService.locate(
                    query: Self.str("query", args), explicitPath: Self.str("explicitPath", args),
                    gitRemote: Self.str("gitRemote", args), branch: Self.str("branch", args),
                    filename: Self.str("filename", args),
                    chooseFolderIfMissing: Self.flag("chooseFolderIfMissing", args), context: context))
        case "workspace_list":
            return try encodeCodable(
                try await workspaceService.list(
                    path: Self.str("path", args), candidatePath: Self.str("candidatePath", args),
                    maxEntries: Self.int("maxEntries", args)))
        case "workspace_read":
            let file = try await workspaceService.read(
                path: try Self.req("path", args), candidatePath: Self.str("candidatePath", args),
                startLine: Self.int("startLine", args), endLine: Self.int("endLine", args))
            // Reading the person's own project leaves every site as open as before. What it says still asks on its way out.
            signedInText.record(
                file.content, fromFile: file.relativePath, links: Self.addresses(in: file.content).map(\.absoluteString)
            )
            return try encodeCodable(file)
        case "workspace_write":
            return try encodeCodable(
                try await workspaceService.write(
                    path: try Self.req("path", args), content: Self.str("content", args),
                    oldText: Self.str("oldText", args), newText: Self.str("newText", args),
                    candidatePath: Self.str("candidatePath", args), expectedSha256: Self.str("expectedSha256", args),
                    context: context))
        case "workspace_run":
            return try encodeCodable(
                try await workspaceService.run(
                    command: try Self.req("command", args), candidatePath: Self.str("candidatePath", args),
                    timeoutSeconds: Self.dbl("timeoutSeconds", args), context: context))
        case "orchestrator_capabilities":
            return try encodeCodable(
                await requireOrchestrationHost(context: context).capabilities(search: Self.str("search", args)))
        case "delegate_task":
            return try await executeDelegateTask(args: args, context: context)
        case "task_status":
            return try encodeCodable(
                try await requireOrchestrationHost(context: context).taskStatus(
                    taskID: try Self.uuid("taskId", args)))
        case "task_cancel":
            return try encodeCodable(
                try await requireOrchestrationHost(context: context).taskCancel(
                    taskID: try Self.uuid("taskId", args)))
        case "thread": return try await executeThreadAction(args: args, context: context)
        case "watch": return try await executeWatchAction(args: args, context: context)
        case AgentToolCatalog.requestSecretToolName: return try await executeRequestSecret(args: args, context: context)
        case AgentToolCatalog.askQuestionToolName: return try await executeAskQuestion(args: args)
        case AgentToolCatalog.visualsGuideToolName: return Self.json(["guide": pack[.visualsGuide]])
        case AgentToolCatalog.toolSearchToolName: return try await executeToolSearch(args: args, context: context)
        case "device": return try await executeDeviceTool(args: args, context: context)
        case "schedule_task": return try await executeScheduleTask(args: args, context: context)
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
            let result = try await bridge.vaultNewPassword(tabID: tabID, account: Self.str("account", args))
            await finishVaultUse(
                .newPassword, site: result.site, account: result.account, tabID: tabID, bridge: bridge,
                context: context)
            return try encodeCodable(result)
        default: throw AgentDispatchError.unknownTool(name)
        }
    }
    private func executeBrowserScreenshot(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let annotated = Self.flag("annotated", args)
        // Only a picture without refs drawn on it has what is secret covered.
        guard remote == nil || !annotated else {
            throw Self.blocked("Another device can't take an annotated screenshot. Take it without `annotated`.")
        }
        let (bridge, tabID) = try await tabToUse(from: args)
        if (Self.str("format", args))?.lowercased() == "pdf" {
            guard remote == nil else {
                throw Self.blocked("Another device can't save a PDF on this Mac. Take a PNG or JPEG instead.")
            }
            try enforceTrustDial(toolName: "browser_act", mode: await context.currentPermissions().mode)
            return Self.json(["ok": true, "path": try await bridge.savePDF(tabID: tabID).path])
        }
        let requested =
            ((Self.str("format", args))?.lowercased()).flatMap {
                $0 == "jpg" ? .jpeg : ScreenshotFormat(rawValue: $0)
            } ?? .jpeg
        let isFullPage = Self.flag("fullPage", args)
        let (ref, selector, shows) = (
            Self.str("ref", args), Self.str("selector", args), Self.flag("show", args)
        )
        let viewportWidth = Self.int("width", args).map { min(max($0, 240), 3840) }
        let colorScheme: String?
        if let rawScheme = Self.optionalNonEmpty(Self.str("colorScheme", args)) {
            let lower = rawScheme.lowercased()
            guard lower == "light" || lower == "dark" else {
                throw Self.invalid("`colorScheme` must be 'light' or 'dark'")
            }
            colorScheme = lower
        } else {
            colorScheme = nil
        }
        let isPart = ref != nil || selector != nil
        let needsCustomView = viewportWidth != nil || colorScheme != nil
        // Another device gets the picture `show` would save here, with what is secret in it covered.
        let isShareable = shows || remote != nil
        let picture =
            isShareable || isPart || needsCustomView
            ? try await bridge.picture(
                tabID: tabID, fullPage: isFullPage, ref: ref, selector: selector,
                viewportWidth: viewportWidth, colorScheme: colorScheme) : nil
        var rawData =
            if let picture { picture.data } else {
                try await bridge.screenshot(tabID: tabID, annotated: annotated, fullPage: isFullPage)
            }
        var (parts, side) = (1, 1_280)
        // One pixel of the picture is one of the page's, so a point in it is where a press goes.
        if isFullPage, !isPart {
            (rawData, parts) = await ScreenshotScaler.part(Self.int("part", args) ?? 1, of: rawData)
            side = 1_800
        } else if let viewportWidth {
            let height = viewportWidth <= 500 ? 844 : (viewportWidth <= 900 ? 1024 : 900)
            side = max(viewportWidth, height)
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
        recordReadOrigin(
            Self.strictCanonicalOrigin(forURLString: await resolveTabURLString(tabID: tabID, bridge: bridge)))
        var output = Self.imagePayload(
            idKey: "tabID", id: tabID.uuidString, data: image.data, format: image.format, extra: ["parts": parts])
        if let engine = picture?.engine {
            output["engine"] = engine
        } else if let tab = await visibleTabs(on: bridge).first(where: { $0.id == tabID }) {
            output["engine"] = tab.engine == .compatibility ? "chromium" : "webkit"
        }
        if let note = picture?.fallbackNote { output["fallbackNote"] = note }
        if let loadNote = await bridge.pageLoadNote(tabID: tabID) { output["loadNote"] = loadNote }
        if shows, remote == nil, let picture {
            try await show(picture, in: &output)
        }
        return Self.json(output)
    }
    /// Keeps `picture` on this Mac and says how a reply shows it.
    private func show(_ picture: BrowserPagePicture, in output: inout [String: Any]) async throws {
        let folder = picturesFolder()
        let saved = try await Task.detached { try picture.saveFile(in: folder) }.value
        output["path"] = saved.path
        output["markdown"] = saved.markdown
        output["parts"] = nil
        output["note"] =
            "The user sees nothing yet. They see this picture, all of it, once your reply has the line in `markdown` as it is. Its passwords and card numbers are covered already."
    }
    private func executeEvaluate(
        name: String, args: [String: Any], context: AgentPolicyContext
    ) async throws -> String {
        let bridge = try requireBridge()
        let tabID = try await resolveAndAuthorizeTabID(
            from: args, bridge: bridge, uses: args["query"] != nil ? nil : context)
        let rawQuery = Self.optionalTrimmed((args["query"] ?? args["expression"]) as? String)
        let presetName = rawQuery?.lowercased()
        let tabURL = await resolveTabURLString(tabID: tabID, bridge: bridge)
        let output: String
        var payload: [String: Any] = ["tabID": tabID.uuidString]
        if let presetName, let safeJS = Self.safeEvaluateExpression(for: presetName) {
            output = try await bridge.evaluateReadOnly(tabID: tabID, expression: safeJS)
            payload["query"] = presetName
        } else {
            guard args["query"] == nil, let expression = rawQuery else {
                throw Self.invalid(
                    "browser_evaluate needs `expression` or a `query` preset: title, url, selection, headings, status_text, visible_text, links_count"
                )
            }
            let world = ((Self.str("world", args)) ?? "agent").lowercased()
            guard world == "agent" || world == "page" else { throw Self.invalid("`world` must be agent or page") }
            guard let approvedOrigin = Self.strictCanonicalOrigin(forURLString: tabURL) else {
                throw Self.invalid("Cannot run custom JavaScript on a page without a verifiable origin.")
            }
            try await authorizeScriptEvaluation(
                expression, tabID: tabID, tabURL: tabURL, bridge: bridge, context: context)
            try await checkStillAllowed(name, context: context)
            output = try await bridge.evaluateScript(
                tabID: tabID, expression: expression, inPageWorld: world == "page", expectedOrigin: approvedOrigin)
            payload["world"] = world
            invalidatePendingGrantsOnMutation()
        }
        recordReadOrigin(Self.strictCanonicalOrigin(forURLString: tabURL))
        let safeOutput = SecretRedactor.redact(output)
        recordText(safeOutput, url: tabURL, isSignedIn: SignedInSigns.areShown(in: output), links: [])
        payload["result"] = safeOutput
        return Self.json(payload)
    }
    private func executeConsole(args: [String: Any]) async throws -> String {
        let (bridge, tabID) = try await tabToUse(from: args)
        let rawLevel = ((Self.str("level", args)) ?? "all").lowercased()
        let level = rawLevel == "all" ? nil : AgentConsoleLevel(rawValue: rawLevel == "warning" ? "warn" : rawLevel)
        guard rawLevel == "all" || level != nil else {
            throw Self.invalid("`level` must be all, log, info, warn, error, or debug")
        }
        let limit = Self.listLimit(args["limit"])
        let entries: [[String: Any]] = try await bridge.consoleEntries(
            tabID: tabID, level: level, limit: limit, clear: Self.flag("clear", args)
        ).filter { level == nil || $0.level == level }.suffix(limit).map { entry in
            var item: [String: Any] = [
                "level": entry.level.rawValue,
                "message": Self.redactTelemetry(entry.message),
                "timestampMs": Self.integerMs(entry.timestampMs),
            ]
            if let source = entry.source { item["source"] = Self.redactTelemetry(source) }
            return item
        }
        return try await encodeTelemetry(entries, tabID: tabID, bridge: bridge)
    }
    private func executeInspect(args: [String: Any]) async throws -> String {
        let (bridge, tabID) = try await tabToUse(from: args)
        let ref = Self.optionalNonEmpty(Self.str("ref", args))
        let selector = Self.optionalNonEmpty(Self.str("selector", args))
        let x = Self.doubleArg(args["x"])
        let y = Self.doubleArg(args["y"])
        guard (x == nil) == (y == nil) else {
            throw Self.invalid("browser_inspect requires both 'x' and 'y' when inspecting by coordinates")
        }
        guard ref != nil || selector != nil || (x != nil && y != nil) else {
            throw Self.invalid("browser_inspect requires 'ref', 'selector', or both 'x' and 'y'")
        }
        let raw = try await bridge.inspectElement(tabID: tabID, ref: ref, selector: selector, x: x, y: y)
        // No folder is known here to check a source against, so none is given as a file's place on this Mac.
        let clean = PageDevToolsScript.sanitizeInspection(raw).withoutLocalPaths()
        let tabURL = await resolveTabURLString(tabID: tabID, bridge: bridge)
        recordReadOrigin(Self.strictCanonicalOrigin(forURLString: tabURL))
        return try encodeCodable(clean)
    }
    private func attachingNewErrors(_ payload: inout [String: Any], tabID: UUID, bridge: any OhmBrowserBridge) async {
        let errors = await bridge.newDevErrors(for: tabID).map(Self.redactTelemetry)
        guard !errors.isEmpty else { return }
        payload["newErrors"] = errors
        // The page wrote these, as it does what `browser_console` reads.
        let tabURL = await resolveTabURLString(tabID: tabID, bridge: bridge)
        recordReadOrigin(Self.strictCanonicalOrigin(forURLString: tabURL))
    }
    private func executeNetwork(args: [String: Any]) async throws -> String {
        let (bridge, tabID) = try await tabToUse(from: args)
        let statusMin = Self.intArg(args["statusMin"] ?? args["status"])
        let urlContains = (Self.str("urlContains", args)).flatMap { $0.isEmpty ? nil : $0 }
        let verbose = Self.flag("verbose", args)
        let limit = Self.listLimit(args["limit"], defaultLimit: 20)
        // Pre-filter status before redaction, redact URL before urlContains to prevent secret-guessing oracles,
        // and defer errorText redaction until after slicing to limit.
        let entries: [[String: Any]] = try await bridge.networkEntries(
            tabID: tabID, statusMin: statusMin, urlContains: nil, limit: urlContains == nil ? limit : 500,
            clear: Self.flag("clear", args)
        ).compactMap { entry -> (AgentNetworkEntry, String)? in
            guard statusMin.map({ entry.errorText != nil || (entry.status ?? 0) >= $0 }) ?? true else { return nil }
            let safeURL = Self.redactTelemetry(entry.url)
            guard urlContains.map({ safeURL.localizedCaseInsensitiveContains($0) }) ?? true else { return nil }
            return (entry, safeURL)
        }.suffix(limit).map { entry, safeURL in
            var item: [String: Any] = ["url": safeURL, "method": entry.method]
            if let status = entry.status { item["status"] = status }
            if let resourceType = entry.resourceType {
                item[verbose ? "resourceType" : "type"] = resourceType
            }
            if let durationMs = entry.durationMs, durationMs.isFinite { item["durationMs"] = durationMs }
            if verbose {
                item["timestampMs"] = Self.integerMs(entry.timestampMs)
                if let mimeType = entry.mimeType { item["mimeType"] = mimeType }
                if let transferSize = entry.transferSize { item["transferSize"] = transferSize }
            }
            if let errorText = entry.errorText { item["errorText"] = Self.redactTelemetry(errorText) }
            return item
        }
        return try await encodeTelemetry(entries, tabID: tabID, bridge: bridge)
    }

    // MARK: - Private Secrets

    private func requireBridge() throws -> any OhmBrowserBridge {
        guard let bridge else { throw Self.invalid("Browser bridge unavailable") }
        return bridge
    }
    private func requireNonPrivate(_ context: AgentPolicyContext) throws {
        guard !context.isPrivateSpace else { throw AgentDispatchError.privateSpaceReadBlocked }
    }
    private func requireMemoryVault(context: AgentPolicyContext) throws -> (MemoryVault, MemoryAccessContext) {
        let access = context.effectiveMemoryAccess
        guard !access.isPrivateSpace else { throw AgentDispatchError.privateSpaceMemoryBlocked }
        guard let memoryVault else { throw Self.invalid("Memory vault unavailable") }
        return (memoryVault, access)
    }
    private func waitingForPerson<T>(_ body: () async throws -> T) async rethrows -> T {
        personWait.begin()
        AgentToolDeadline.current?.pause()
        defer {
            AgentToolDeadline.current?.resume()
            personWait.end()
        }
        return try await body()
    }
    private func requireWatcher<W>(
        _ provider: (@Sendable () async -> W?)?, context: AgentPolicyContext
    ) async throws -> (UUID, W) {
        try requireNonPrivate(context)
        guard let threadID = watcherThreadID, let watcher = await provider?() else {
            throw AgentDelegationError.unavailable
        }
        return (threadID, watcher)
    }
    private func requireOrchestrationHost(context: AgentPolicyContext) throws -> any AgentOrchestrationHost {
        guard !context.isPrivateSpace else { throw AgentDelegationError.privateOrLocked }
        guard let orchestrationHost else { throw AgentDelegationError.unavailable }
        return orchestrationHost
    }
    private func executeWatchBackground(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        guard !context.isPrivateSpace else { throw AgentDispatchError.privateSpaceReadBlocked }
        guard let threadID = watcherThreadID else {
            throw Self.blocked("Background watching is unavailable in this session.")
        }
        let action = Self.str("action", args) ?? "start"
        switch action {
        case "list":
            let commands = await backgroundCommandWatcherProvider?()?.snapshots(forThread: threadID) ?? []
            let downloads = await downloadWatchHostProvider?()?.listWatchedDownloads(threadID: threadID) ?? []
            let commandItems = commands.map {
                [
                    "id": $0.id.uuidString,
                    "kind": "command",
                    "title": $0.title,
                    "command": $0.command,
                    "output": $0.output,
                ]
            }
            let downloadItems = downloads.map {
                [
                    "id": $0.id.uuidString,
                    "kind": "download",
                    "downloadId": $0.downloadID.uuidString,
                    "title": $0.title,
                    "state": $0.state,
                    "path": $0.path ?? "",
                ]
            }
            return Self.json(["items": commandItems + downloadItems])
        case "stop":
            let id = try Self.uuid("id", args)
            let stoppedCommand = await backgroundCommandWatcherProvider?()?.stop(id: id, forThread: threadID) ?? false
            let stoppedDownload =
                stoppedCommand
                ? false
                : await downloadWatchHostProvider?()?.unwatchDownload(id: id, threadID: threadID) ?? false
            return Self.json(["ok": stoppedCommand || stoppedDownload, "id": id.uuidString])
        case "start":
            let rawDownload = Self.trimmed(Self.str("downloadId", args) ?? "")
            if !rawDownload.isEmpty {
                guard let downloadID = UUID(uuidString: rawDownload) else {
                    throw Self.invalid("downloadId must be a valid UUID from browser_menu(list: \"downloads\")")
                }
                guard let host = await downloadWatchHostProvider?() else {
                    throw Self.blocked("Download watching is unavailable in this session.")
                }
                let watched = try await host.watchDownload(
                    id: downloadID, title: Self.str("title", args), threadID: threadID)
                return try encodeCodable(watched)
            }
            let command = Self.trimmed(Self.str("command", args) ?? "")
            guard !command.isEmpty else {
                throw Self.invalid("watch start requires 'command' or 'downloadId'")
            }
            guard let watcher = await backgroundCommandWatcherProvider?() else {
                throw Self.blocked("Background command watching is unavailable in this session.")
            }
            let mode = await context.currentPermissions().mode
            guard mode != .look else {
                throw AgentDispatchError.deniedByTrustDial(mode: mode, tool: "watch")
            }
            let spec = try await workspaceService.prepareBackgroundCommand(
                command: command,
                candidatePath: Self.str("folder", args) ?? Self.str("candidatePath", args),
                timeoutSeconds: Self.dbl("timeoutSeconds", args),
                context: context,
                isSandboxed: mode != .handsFree)
            let title = Self.trimmed(Self.str("title", args) ?? "")
            let watch = try watcher.start(
                threadID: threadID,
                title: title.isEmpty ? HarnessToolKind.readableCommandTitle(command) : title,
                command: command,
                spec: spec)
            return Self.json([
                "id": watch.id.uuidString,
                "kind": "command",
                "title": watch.title,
                "workingDirectory": watch.workingDirectory,
                "status": "running",
                "next":
                    "Running detached outside this turn at zero tokens. End your turn now; Ohm wakes this chat immediately when it finishes.",
            ])
        default: throw Self.invalid("Unknown watch action '\(action)'")
        }
    }
    private func executeWatchPullRequest(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let (threadID, watcher) = try await requireWatcher(pullRequestWatcherProvider, context: context)
        let action = try Self.req("action", args)
        switch action {
        case "list": return try encodeCodable(watcher.watches(forThread: threadID))
        case "watch":
            let repo = Self.trimmed(try Self.req("repository", args))
            guard !repo.isEmpty, let prNumber = Self.int("prNumber", args), prNumber > 0 else {
                throw Self.invalid("watch pr_watch requires non-empty 'repository' and positive 'prNumber'")
            }
            let until: OhmPRWatchUntil =
                try Self.optionalEnumArg(
                    "until", in: args, error: "until must be 'checksAndReviews' or 'merged'") ?? .checksAndReviews
            return try encodeCodable(
                watcher.watch(threadID: threadID, repository: repo, prNumber: prNumber, until: until))
        case "unwatch":
            if let rawID = Self.str("id", args), !rawID.isEmpty {
                let id = try Self.uuid("id", args)
                return Self.json(["ok": watcher.unwatch(id: id), "id": id.uuidString])
            }
            let repo = Self.trimmed(try Self.req("repository", args))
            guard let prNumber = Self.int("prNumber", args), prNumber > 0 else {
                throw Self.invalid("watch pr_unwatch requires 'id' or ('repository' and 'prNumber')")
            }
            let match = watcher.watches(forThread: threadID).first { $0.repository == repo && $0.prNumber == prNumber }
            return Self.json([
                "ok": match.map { watcher.unwatch(id: $0.id) } ?? false, "repository": repo, "prNumber": prNumber,
            ])
        default: throw Self.invalid("Unknown watch PR action '\(action)'")
        }
    }
    private static func orchestrationTarget(from dict: [String: Any]) -> AgentOrchestrationTarget {
        AgentOrchestrationTarget(
            provider: Self.str("provider", dict), model: Self.str("model", dict),
            effort: Self.str("effort", dict), mac: Self.str("mac", dict),
            workspace: Self.str("workspace", dict))
    }
    private static func uuidArg(_ name: String, in args: [String: Any]) throws -> UUID {
        guard let id = UUID(uuidString: try string(name, in: args)) else {
            throw Self.invalid("\(name) must be a valid UUID")
        }
        return id
    }
    private func requireSecretDeliveryAllowed(context: AgentPolicyContext) async throws {
        let mode = await context.currentPermissions().mode
        guard EphemeralSecretVault.isAllowedDelivery(isPrivateSpace: context.isPrivateSpace, mode: mode) else {
            throw context.isPrivateSpace
                ? AgentDispatchError.privateSpaceReadBlocked
                : AgentDispatchError.deniedByTrustDial(mode: mode, tool: AgentToolCatalog.requestSecretToolName)
        }
    }
    private func executeRequestSecret(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        try await requireSecretDeliveryAllowed(context: context)
        let title = Self.trimmed(try Self.req("title", args))
        let reason = Self.trimmed(try Self.req("reason", args))
        guard !title.isEmpty, !reason.isEmpty else {
            throw Self.invalid("request_secret requires non-empty 'title' and 'reason'")
        }
        guard let rawFields = args["fields"] as? [[String: Any]] else {
            throw Self.invalid("request_secret requires a 'fields' array")
        }
        let fields = try rawFields.map { e in
            SecretRequestField(
                name: try Self.req("name", e), label: try Self.req("label", e),
                placeholder: Self.str("placeholder", e), hint: Self.str("hint", e),
                isOptional: Self.flag("isOptional", e), isMultiline: Self.flag("isMultiline", e),
                isSecret: (e["secret"] as? Bool) ?? Self.flag("isSecret", e, true))
        }
        try EphemeralSecretVault.validateFields(fields)
        let delivery: SecretDeliveryMode =
            try Self.optionalEnumArg("delivery", in: args, error: "delivery must be 'file'") ?? .file
        let ttlSeconds = EphemeralSecretVault.clampedTTL(Self.int("ttlSeconds", args))
        guard let handler = secretPromptHandler else {
            throw Self.blocked(
                "Secret requests require an interactive Ohm UI session; no secret prompt handler is attached.")
        }
        let request = SecretPromptRequest(
            title: title, reason: reason, fields: fields, delivery: delivery, ttlSeconds: ttlSeconds)
        let response = await waitingForPerson { await handler(request) }
        guard !Task.isCancelled else { throw AgentDispatchError.sessionStopped }
        try await requireSecretDeliveryAllowed(context: context)
        guard response.approved else { throw Self.blocked("The person cancelled the secret request.") }
        var accepted: [String: String] = [:]
        for field in fields {
            let value = response.values[field.name] ?? ""
            guard !value.isEmpty || field.isOptional else {
                throw Self.blocked("Required secret field '\(field.name)' was left empty.")
            }
            if !value.isEmpty { accepted[field.name] = value }
        }
        let files = try await secretVault.writeFiles(values: accepted, ttlSeconds: ttlSeconds)
        return Self.json([
            "ok": true, "delivery": delivery.rawValue, "files": files, "fields": accepted.keys.sorted(),
            "ttlSeconds": ttlSeconds,
            "note": "Values were written to 0600 temp files and omitted from chat; cleaned up at turn end or TTL.",
        ])
    }

    private func executeAskQuestion(args: [String: Any]) async throws -> String {
        let request: UserQuestionRequest
        do { request = try UserQuestionRequest(toolArguments: args) } catch {
            throw Self.invalid(error.localizedDescription)
        }
        guard let questionHandler else {
            throw Self.blocked("Nobody can answer questions here. Use your best judgment and say what you assumed.")
        }
        let response = await waitingForPerson { await questionHandler(request) }
        guard !Task.isCancelled else { throw AgentDispatchError.sessionStopped }
        return Self.json(response.toolResult)
    }

    // MARK: - Merged Action Dispatchers

    private func executeThreadAction(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        switch try Self.req("action", args) {
        case "list":
            let req = AgentThreadListRequest(
                mac: Self.str("mac", args), query: Self.str("query", args),
                includeSubagents: Self.flag("includeSubagents", args), limit: Self.int("limit", args) ?? 25)
            return try encodeCodable(try await requireOrchestrationHost(context: context).threadList(req))
        case "read":
            return try encodeCodable(
                try await requireOrchestrationHost(context: context).threadRead(
                    threadID: try Self.uuid("threadId", args), maxTurns: Self.int("maxTurns", args)))
        case "launch":
            let host = try requireOrchestrationHost(context: context)
            let req = AgentThreadLaunchRequest(
                message: try Self.req("message", args), title: Self.str("title", args),
                folder: Self.str("folder", args), target: Self.orchestrationTarget(from: args),
                isolation: (Self.str("isolation", args)).flatMap(AgentDelegationIsolation.init(rawValue:)) ?? .shared,
                callerTrustDial: await context.currentPermissions().mode)
            return try encodeCodable(try await host.threadLaunch(req))
        case "send":
            let req = AgentThreadSendRequest(
                threadId: try Self.uuid("threadId", args), message: try Self.req("message", args),
                mode: (Self.str("mode", args)).flatMap(AgentThreadSendMode.init(rawValue:)) ?? .auto)
            return try encodeCodable(try await requireOrchestrationHost(context: context).threadSend(req))
        case let other: throw Self.invalid("thread `action` must be list, read, send, or launch (got '\(other)')")
        }
    }
    private func executeWatchAction(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let action = try Self.req("action", args)
        switch action {
        case "pr_watch", "pr_unwatch", "pr_list":
            var mapped = args
            mapped["action"] = String(action.dropFirst(3))
            return try await executeWatchPullRequest(args: mapped, context: context)
        case "start", "list", "stop":
            return try await executeWatchBackground(args: args, context: context)
        default:
            throw Self.invalid(
                "watch `action` must be start, list, stop, pr_watch, pr_unwatch, or pr_list (got '\(action)')")
        }
    }
    private func executeMemoryAction(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        switch (Self.str("action", args) ?? "recall").lowercased() {
        case "recall": return try await executeMemoryRecall(args: args, context: context)
        case "search": return try await executeMemorySearch(args: args, context: context)
        case "read": return try await executeMemoryRead(args: args, context: context)
        case "remember": return try await executeMemoryRemember(args: args, context: context)
        case "forget": return try await executeMemoryForget(args: args, context: context)
        case let other:
            throw Self.invalid("memory `action` must be recall, search, read, remember, or forget (got '\(other)')")
        }
    }

    // MARK: - Devices & Schedule

    private func executeDeviceTool(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        try requireNonPrivate(context)
        let action = try Self.req("action", args)
        let devices = resolvedDeviceController()
        if action == "list" {
            return try encodeCodable(
                await devices.listDevices(
                    forceRefresh: Self.flag("forceRefresh", args),
                    includePhysical: Self.flag("includePhysical", args, true)))
        }
        let id = try Self.req("deviceId", args)
        let owner = watcherThreadID.map { "thread:\($0.uuidString)" } ?? "default"
        switch action {
        case "open":
            let opened = try await devices.openDevice(id: id, owner: owner)
            await onDeviceOpened?(opened.device.id)
            var payload = OhmJSON.parseObject(try encodeCodable(opened)) ?? [:]
            if Self.flag("returnSnapshot", args) {
                let snap = try await devices.snapshot(deviceID: opened.device.id, diffFromPrevious: false)
                payload["snapshot"] = snap.text
            }
            return Self.json(payload)
        case "snapshot":
            let snap = try await devices.snapshot(
                deviceID: id, interactiveOnly: Self.flag("interactiveOnly", args),
                diffFromPrevious: Self.flag("diff", args, true), maxDepth: Self.int("maxDepth", args))
            var payload: [String: Any] = [
                "deviceId": snap.deviceID, "text": snap.text,
                "isDiff": snap.isDiff, "unchangedCount": snap.unchangedCount,
            ]
            if snap.truncated { payload["truncated"] = true }
            if let reason = snap.fallbackReason { payload["fallbackReason"] = reason }
            return Self.json(payload)
        case "logs":
            let entries = try await devices.logs(
                deviceID: id, lastSeconds: Self.int("lastSeconds", args) ?? 30,
                maxLines: Self.int("maxLines", args) ?? 120, maxChars: Self.int("maxChars", args) ?? 8_000,
                filter: Self.str("filter", args))
            return Self.json([
                "deviceId": id,
                "text": entries.map(\.line).joined(separator: "\n"),
                "lineCount": entries.count,
            ])
        case "screenshot":
            let format: ScreenshotFormat = (Self.str("format", args))?.lowercased() == "png" ? .png : .jpeg
            let shot = try await devices.screenshot(
                deviceID: id, maxWidth: Self.int("maxWidth", args) ?? 1_024, format: format)
            var out = Self.imagePayload(
                idKey: "deviceId", id: shot.deviceID, data: shot.data, format: shot.format,
                extra: ["width": shot.width, "height": shot.height])
            if Self.flag("show", args) {
                let folder = picturesFolder()
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let file = folder.appending(
                    path: "device-\(UUID().uuidString.prefix(8)).\(shot.format == .jpeg ? "jpg" : "png")")
                try shot.data.write(to: file, options: .atomic)
                out["path"] = file.path
                out["markdown"] = "![Device screenshot](\(file.absoluteString))"
            }
            return Self.json(out)
        case "close":
            let shutdown = Self.flag("shutdown", args)
            let didShutdown = try await devices.closeDevice(id: id, owner: owner, forceShutdown: shutdown)
            return Self.json(["ok": true, "deviceId": id, "shutdown": didShutdown])
        default:
            let deviceAction = try Self.parseDeviceAction(args)
            if let device = await devices.listDevices(forceRefresh: false, includePhysical: true).devices.first(
                where: { $0.id == id || $0.udid == id || $0.serial == id || $0.name == id }),
                device.isPhysical
            {
                try await authorize(
                    AgentApprovalRequest(
                        toolName: "device", domain: device.name,
                        actionSummary: "Control physical device “\(device.name)” (\(deviceAction.actionName))",
                        reversibility: .irreversible, kind: .command),
                    asksAlways: true, context: context)
            }
            return try encodeCodable(try await devices.act(deviceID: id, action: deviceAction, owner: owner))
        }
    }
    private static func validatedDeviceCoord(_ key: String, in args: [String: Any]) throws -> Double? {
        guard let raw = args[key], !(raw is NSNull) else { return nil }
        guard let value = doubleArg(raw), value.isFinite, value >= -10_000, value <= 100_000 else {
            throw Self.invalid("\(key) must be a finite number between -10000 and 100000")
        }
        return value
    }
    private static func validatedDeviceDuration(_ args: [String: Any], default fallback: Int) throws -> Int {
        guard let raw = args["durationMs"], !(raw is NSNull) else { return fallback }
        guard let value = doubleArg(raw), value.isFinite, value >= 0, value <= 60_000 else {
            throw Self.invalid("durationMs must be a finite number between 0 and 60000")
        }
        return Int(value)
    }
    private static func parseDeviceAction(_ args: [String: Any]) throws -> OhmDeviceAction {
        let kind = try string("action", in: args)
        let (x, y, ref) = (
            try validatedDeviceCoord("x", in: args), try validatedDeviceCoord("y", in: args), Self.str("ref", args)
        )
        switch kind {
        case "tap": return .tap(x: x, y: y, ref: ref)
        case "doubleTap": return .doubleTap(x: x, y: y, ref: ref)
        case "longPress":
            return .longPress(x: x, y: y, ref: ref, durationMs: try validatedDeviceDuration(args, default: 800))
        case "swipe":
            guard let x, let y,
                let x2 = try validatedDeviceCoord("x2", in: args),
                let y2 = try validatedDeviceCoord("y2", in: args)
            else {
                throw Self.invalid("swipe requires x, y, x2, and y2")
            }
            return .swipe(
                x1: x, y1: y, x2: x2, y2: y2, durationMs: try validatedDeviceDuration(args, default: 300))
        case "type": return .type(text: try string("text", in: args))
        case "fill": return .fill(ref: try string("ref", in: args), text: try string("text", in: args))
        case "key": return .key(code: try string("code", in: args))
        case "button": return .button(try requiredEnumArg("button", in: args, error: "Unknown button name"))
        case "rotate": return .rotate(try requiredEnumArg("orientation", in: args, error: "Unknown orientation"))
        case "openURL": return .openURL(try string("url", in: args))
        case "install": return .installApp(path: try string("path", in: args))
        case "launch":
            return .launchApp(
                bundleID: try string("bundleId", in: args), arguments: args["arguments"] as? [String] ?? [])
        case "terminate": return .terminateApp(bundleID: try string("bundleId", in: args))
        case "appearance":
            return .setAppearance(
                try requiredEnumArg("appearance", in: args, error: "appearance must be 'light' or 'dark'"))
        case "location":
            guard let lat = dbl("latitude", args), let lon = dbl("longitude", args) else {
                throw Self.invalid("location requires latitude and longitude")
            }
            return .setLocation(latitude: lat, longitude: lon)
        case "statusBar":
            return .setStatusBar(
                time: Self.str("time", args), batteryLevel: int("batteryLevel", args),
                wifiBars: int("wifiBars", args), cellularBars: int("cellularBars", args))
        case "pbcopy": return .pasteboardCopy(try string("text", in: args))
        case "pbpaste": return .pasteboardPaste
        default: throw Self.invalid("Unknown device action '\(kind)'")
        }
    }
    private func validatedTaskWorkspace(_ raw: String?) async throws -> String? {
        let trimmed = Self.trimmed(raw)
        guard !trimmed.isEmpty else { return nil }
        guard let canonical = OhmWorkspaceService.validatedWorkspaceDirectory(trimmed) else {
            throw Self.blocked("Scheduled task workspacePath is not an authorized folder.")
        }
        if let bound = await workspaceService.boundWorkspaceURL,
            let boundCanonical = OhmWorkspaceService.canonicalPath(bound.path),
            !OhmWorkspaceService.isInside(canonical, root: boundCanonical)
        {
            throw Self.blocked("Scheduled task workspacePath must be inside the bound workspace.")
        }
        return canonical
    }
    private func authorizeSchedule(
        title: String, prompt: String, verb: String, schedule: OhmTaskSchedule,
        command: String?, workspace: String?, context: AgentPolicyContext
    ) async throws {
        let permissions = await context.currentPermissions()
        guard permissions.mode != .look else { throw Self.blocked("Scheduled tasks require write access.") }
        guard let command else {
            if !schedule.isOnce {
                try await authorize(
                    AgentApprovalRequest(
                        toolName: "schedule_task", domain: "",
                        actionSummary: "\(verb) recurring scheduled task “\(title)”",
                        reversibility: .ohmCanUndo, detail: prompt, kind: .command), asksAlways: true, context: context)
            }
            return
        }
        let directory = workspace ?? FileManager.default.homeDirectoryForCurrentUser.path
        let request = AgentApprovalRequest(
            toolName: "schedule_task", domain: "",
            actionSummary: "\(verb) scheduled shell command in \(directory)\n\(command)",
            reversibility: .irreversible, detail: "gateCommand\n\(command)\nworkspacePath\n\(directory)\n\n\(prompt)",
            kind: .command)
        let approved = try await authorize(request, asksAlways: true, context: context)
        let current = await context.currentPermissions()
        guard !Task.isCancelled,
            ScheduledTaskGatePolicy().allows(
                isPrivate: context.isPrivateSpace || context.effectiveMemoryAccess.isPrivateSpace,
                readOnly: current.mode == .look, fullAccess: current.hasFullAccess, approved: approved)
        else { throw Self.blocked("Gate command requires approval.") }
    }

    private struct WebhookArguments: Decodable {
        struct Signing: Decodable {
            let header: String
            let encoding: OhmWebhookSchedule.Signature.Encoding?
            let prefix: String?
            let secret: String?
            let secretRef: String?
        }
        let signature: Signing?
        let filters: [OhmWebhookSchedule.Filter]?
        let dedupe: OhmWebhookSchedule.Dedupe?
        let maxDeliveryAgeMinutes: Int?
    }

    private func taskSchedule(_ args: [String: Any], existing: OhmTaskSchedule? = nil) async throws -> OhmTaskSchedule {
        let webhook =
            Self.str("scheduleType", args) == "webhook" || (args["scheduleType"] == nil && existing?.webhook != nil)
        guard webhook else {
            if let existing, args["scheduleType"] == nil { return existing }
            return try Self.parseTaskSchedule(args)
        }
        var hook = existing?.webhook ?? OhmWebhookSchedule()
        let options = try Self.jsonDecoder.decode(
            WebhookArguments.self, from: JSONSerialization.data(withJSONObject: args))
        if let sign = options.signature {
            let secret: String
            if let path = sign.secretRef, sign.secret == nil {
                secret = try await secretVault.signingSecret(at: path)
            } else if let raw = sign.secret, sign.secretRef == nil {
                secret = raw
            } else {
                throw Self.invalid("Specify either secretRef or secret.")
            }
            hook.signature = .init(
                header: sign.header, encoding: sign.encoding ?? .hex, prefix: sign.prefix ?? "", secret: secret)
        }
        if let filters = options.filters { hook.filters = filters }
        if let dedupe = options.dedupe { hook.dedupe = dedupe }
        if let age = options.maxDeliveryAgeMinutes { hook.maxDeliveryAgeMinutes = age }
        try hook.validate()
        return .webhook(hook)
    }

    private func resolvedTaskModel(
        args: [String: Any], existing: OhmScheduledTask? = nil
    ) async throws -> OhmScheduledTask.ModelSelection {
        let rawProvider = Self.str("provider", args)
        let rawModel = Self.str("model", args)
        let rawEffort = Self.str("effort", args)
        guard rawProvider != nil || rawModel != nil || rawEffort != nil else {
            return .init(providerID: existing?.providerID, modelID: existing?.modelID, effortID: existing?.effortID)
        }
        let clearsModel =
            rawModel?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "default"
            || (rawModel == nil
                && rawProvider?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "default")
        if clearsModel {
            return .init()
        }
        guard let host = orchestrationHost else {
            throw Self.blocked("Provider list is unavailable to validate model selection.")
        }
        let caps = try await host.capabilities(search: nil)
        let providers = (caps.macs.first(where: \.isLocal) ?? caps.macs.first)?.providers ?? []
        return try OhmScheduledTask.resolveModel(
            provider: rawProvider, model: rawModel, effort: rawEffort, existing: existing, in: providers)
    }

    private func executeScheduleTask(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        try requireNonPrivate(context)
        guard !context.effectiveMemoryAccess.isPrivateSpace, await context.currentPermissions().mode != .look else {
            throw Self.blocked("Scheduled tasks require a non-private Space and write access.")
        }
        guard args["gateScript"] == nil,
            args["gateCommand"] == nil || args["gateCommand"] is String,
            args["workspacePath"] == nil || args["workspacePath"] is String
        else { throw Self.invalid("Use gateCommand and workspacePath strings for scheduled gates.") }
        let store = try await resolvedScheduledTaskStore()
        let action = try Self.req("action", args)
        func reply(_ task: OhmScheduledTask) async -> String {
            let base = task.schedule.webhook == nil ? nil : await store.webhookServer?.publicBaseURL()
            return Self.json(store.reply(for: task, publicBase: base))
        }
        let spaceID: UUID?
        if let rawSpace = context.memoryAccess?.spaceID, !rawSpace.isEmpty {
            guard let parsed = UUID(uuidString: rawSpace) else {
                throw Self.blocked("Invalid space identifier for schedule_task.")
            }
            spaceID = parsed
        } else {
            spaceID = nil
        }
        let threadID = watcherThreadID
        guard threadID != nil || allowsUnthreadedScheduleAccess else {
            throw Self.blocked("schedule_task requires an active thread.")
        }
        let visible = await scheduleSpaces?()
        let tasks =
            threadID == nil
            ? store.allTasks().filter { task in
                guard let visible else { return true }
                return task.ownerSpaceID.map(visible.contains) ?? false
            } : store.list(ownerThreadID: threadID, ownerSpaceID: spaceID)
        if action == "list" {
            let base = await store.webhookServer?.publicBaseURL()
            return OhmJSON.string(tasks.map { store.reply(for: $0, publicBase: base) })
        }
        if action == "create" {
            guard let threadID else { throw Self.blocked("schedule_task requires an active thread.") }
            let schedule = try await taskSchedule(args)
            let title = try Self.req("title", args)
            let prompt = try Self.req("prompt", args)
            let sendMode: OhmScheduledTaskSendMode =
                try Self.optionalEnumArg("sendMode", in: args, error: "sendMode must be 'queue' or 'auto'") ?? .queue
            let defaultWorkspace = await workspaceService.boundWorkspaceURL?.path
            let workspace = try await validatedTaskWorkspace(Self.str("workspacePath", args)) ?? defaultWorkspace
            let command = Self.str("gateCommand", args)
            let modelChoice = try await resolvedTaskModel(args: args)
            try await authorizeSchedule(
                title: title, prompt: prompt, verb: "Create", schedule: schedule, command: command,
                workspace: workspace, context: context)
            return await reply(
                try store.create(
                    title: title, prompt: prompt, schedule: schedule,
                    enabled: Self.flag("enabled", args, true), boundThreadID: threadID, ownerThreadID: threadID,
                    ownerSpaceID: spaceID,
                    freshSession: Self.flag("freshSession", args, true), sendMode: sendMode,
                    providerID: modelChoice.providerID, modelID: modelChoice.modelID, effortID: modelChoice.effortID,
                    gateCommand: command,
                    gateTimeoutSeconds: Self.int("gateTimeoutSeconds", args) ?? 30,
                    skipIfBusy: Self.flag("skipIfBusy", args),
                    notifyOnlyIfActionNeeded: Self.flag("notifyOnlyIfActionNeeded", args),
                    workspacePath: workspace))
        }
        let id = try Self.uuid("id", args)
        guard let existing = tasks.first(where: { $0.id == id }) else {
            throw Self.blocked("Scheduled task not found or belongs to another thread or Space.")
        }
        let owner = existing.ownerThreadID
        let space = existing.ownerSpaceID
        switch action {
        case "update":
            guard threadID != nil else { throw Self.blocked("schedule_task requires an active thread.") }
            let schedule = try await taskSchedule(args, existing: existing.schedule)
            let title = Self.str("title", args) ?? existing.title
            let prompt = Self.str("prompt", args) ?? existing.prompt
            let workspace = try await validatedTaskWorkspace(Self.str("workspacePath", args)) ?? existing.workspacePath
            let raw = Self.str("gateCommand", args) ?? existing.gateCommand
            let command = raw == "" ? nil : raw
            let sendMode: OhmScheduledTaskSendMode? = try Self.optionalEnumArg(
                "sendMode", in: args, error: "sendMode must be 'queue' or 'auto'")
            let modelChoice = try await resolvedTaskModel(args: args, existing: existing)
            try await authorizeSchedule(
                title: title, prompt: prompt, verb: "Update", schedule: schedule, command: command,
                workspace: workspace, context: context)
            return await reply(
                try store.update(id: id, ownerThreadID: owner, ownerSpaceID: space) { task in
                    guard task == existing else { throw Self.blocked("Task changed during approval. Review it again.") }
                    task.title = title
                    task.prompt = prompt
                    task.schedule = schedule
                    task.gateCommand = command
                    task.workspacePath = workspace
                    task.providerID = modelChoice.providerID
                    task.modelID = modelChoice.modelID
                    task.effortID = modelChoice.effortID
                    if let timeout = Self.int("gateTimeoutSeconds", args) { task.gateTimeoutSeconds = timeout }
                    if let busy = args["skipIfBusy"] as? Bool { task.skipIfBusy = busy }
                    if let quiet = args["notifyOnlyIfActionNeeded"] as? Bool { task.notifyOnlyIfActionNeeded = quiet }
                    if let enabled = args["enabled"] as? Bool { task.enabled = enabled }
                    if let fresh = args["freshSession"] as? Bool { task.freshSession = fresh }
                    if let sendMode { task.sendMode = sendMode }
                })
        case "pause": return await reply(try store.pause(id: id, ownerThreadID: owner, ownerSpaceID: space))
        case "resume": return await reply(try store.resume(id: id, ownerThreadID: owner, ownerSpaceID: space))
        case "delete":
            try store.delete(id: id, ownerThreadID: owner, ownerSpaceID: space)
            return Self.json(["ok": true, "deleted": id.uuidString])
        case "run_now":
            let status = try await store.runNow(id: id, ownerThreadID: owner, ownerSpaceID: space)
            return Self.json(["ok": true, "status": status.rawValue])
        default: throw Self.invalid("Unknown schedule_task action '\(action)'")
        }
    }
    private static func parseTaskSchedule(_ args: [String: Any]) throws -> OhmTaskSchedule {
        switch try string("scheduleType", in: args) {
        case "interval":
            guard let seconds = int("everySeconds", args) else {
                throw Self.invalid("interval requires everySeconds")
            }
            return .interval(everySeconds: seconds)
        case "fixed_time":
            guard let hour = int("hour", args), let minute = int("minute", args) else {
                throw Self.invalid("fixed_time requires hour and minute")
            }
            return .fixedTime(hour: hour, minute: minute, weekdays: (args["weekdays"] as? [Any])?.compactMap(intArg))
        case "once":
            guard let date = ISO8601DateFormatter().date(from: try string("runAt", in: args)) else {
                throw Self.invalid("runAt must be ISO-8601")
            }
            return .once(runAt: date)
        default: throw Self.invalid("scheduleType must be interval, fixed_time, once or webhook")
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
        throw Self.invalid(error)
    }
    private func executeSearch(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let queries = try Self.stringListOrSingle(
            plural: "queries", singular: "query", in: args,
            error: "browser_search requires 'query' or non-empty 'queries'")
        try await authorizeOutboundSearch(queries, context: context)
        let limit = min(max(Self.int("limit", args) ?? 8, 1), 30)
        let fetchTop = max(Self.int("fetchTop", args) ?? 1, 0)
        let grep = Self.optionalTrimmed(Self.str("grep", args))
        let maxChars = max(Self.int("maxChars", args) ?? (queries.count > 1 ? 3_000 : 5_000), 1)
        let maxLinks = queries.count > 1 ? 4 : 5
        let allowedOrigins = await redirectOrigins(context: context)
        var responses = await searchRunner(queries, limit, fetchTop, grep, maxChars)
        if let bridge, !context.isPrivateSpace {
            let refused = responses.enumerated().compactMap { index, response in
                (response.error != nil || response.hits.isEmpty) ? (index, response) : nil
            }
            if !refused.isEmpty {
                let recovered = await refused.concurrentMap { _, response in
                    await Self.searchInHiddenCopy(
                        response, bridge: bridge, limit: limit, fetchTop: fetchTop, grep: grep,
                        maxChars: maxChars, maxLinks: maxLinks, allowedOrigins: allowedOrigins)
                }
                for ((index, _), updated) in zip(refused, recovered) {
                    if let updated { responses[index] = updated }
                }
            }
        }
        for index in responses.indices where responses[index].fetched != nil {
            await recoverBlockedPages(
                in: &responses[index].fetched!, context: context, maxChars: maxChars, maxLinks: maxLinks,
                grep: grep, offset: 0, allowedOrigins: allowedOrigins)
        }
        finishUntrustedRead(responses.flatMap { $0.hits.map(\.url) }, context: context)
        return args["queries"] != nil
            ? OhmJSON.string(responses.map(Self.compactSearchResponse))
            : Self.json(Self.compactSearchResponse(responses[0]))
    }

    private static func isSameSearchEndpoint(_ url: URL) -> Bool {
        url.host?.lowercased() == "lite.duckduckgo.com"
            && (url.path.isEmpty || url.path == "/" || url.path.hasPrefix("/lite"))
    }

    private static func isSearchEngineHost(_ host: String, matching engineHosts: [String]) -> Bool {
        let lower = host.lowercased()
        return engineHosts.contains { raw in
            let base = raw.lowercased().replacingOccurrences(of: "www.", with: "")
            return !base.isEmpty && (lower == base || lower.hasSuffix("." + base))
        }
    }

    private static func searchInHiddenCopy(
        _ response: BrowserFetchService.SearchResponse, bridge: any OhmBrowserBridge, limit: Int, fetchTop: Int,
        grep: String?, maxChars: Int, maxLinks: Int, allowedOrigins: Set<String>?
    ) async -> BrowserFetchService.SearchResponse? {
        guard let searchURL = await bridge.searchAddress(for: response.query),
            let scheme = searchURL.scheme?.lowercased(), scheme == "http" || scheme == "https"
        else { return nil }
        if response.error != nil, isSameSearchEndpoint(searchURL) { return nil }
        guard let tab = try? await bridge.openHiddenCopy(of: searchURL, like: nil) else { return nil }
        let read = try? await bridge.readPage(tabID: tab.id)
        _ = await bridge.closeTab(id: tab.id)
        guard let read else { return nil }
        let body = read.paragraphs.joined(separator: "\n")
        let lowerBody = body.lowercased()
        let isRobotCheck =
            BrowserFetchService.containsChallengeMarker(in: body)
            || lowerBody.contains("unusual traffic")
            || lowerBody.contains("verify you are human")
            || lowerBody.contains("are not a robot")
            || lowerBody.contains("complete the captcha")
        let engineHosts = [searchURL.host, URL(string: read.url)?.host].compactMap { $0 }
        var seen: Set<String> = []
        var hits: [BrowserFetchService.SearchHit] = []
        if !isRobotCheck {
            for link in read.links {
                guard hits.count < limit,
                    let url = URL(string: link.url),
                    let linkScheme = url.scheme?.lowercased(), linkScheme == "http" || linkScheme == "https",
                    let host = url.host, !isSearchEngineHost(host, matching: engineHosts),
                    seen.insert(link.url).inserted
                else { continue }
                let title = link.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { continue }
                let snippet: String
                if let idx = read.paragraphs.firstIndex(where: { $0.localizedCaseInsensitiveContains(title) }) {
                    let match = read.paragraphs[idx].trimmingCharacters(in: .whitespacesAndNewlines)
                    let text =
                        match.count <= title.count + 4 && idx + 1 < read.paragraphs.count
                        ? read.paragraphs[idx + 1].trimmingCharacters(in: .whitespacesAndNewlines) : match
                    snippet = text.count > 240 ? String(text.prefix(239)) + "…" : text
                } else {
                    snippet = ""
                }
                hits.append(BrowserFetchService.SearchHit(title: title, url: link.url, snippet: snippet))
            }
        }
        guard !isRobotCheck, !hits.isEmpty else {
            let original = response.error ?? "No search results found."
            return BrowserFetchService.SearchResponse(
                query: response.query, hits: [], fetched: nil,
                error: "\(original) Open the search with browser_open to view it directly.")
        }
        let fetchCount = max(0, min(fetchTop, min(4, hits.count)))
        let fetched =
            fetchCount > 0
            ? await BrowserFetchService.fetchMany(
                urls: hits.prefix(fetchCount).map(\.url), maxChars: maxChars, maxLinks: maxLinks, grep: grep,
                allowedOrigins: allowedOrigins, question: response.query)
            : nil
        return BrowserFetchService.SearchResponse(
            query: response.query, hits: hits, fetched: fetched, error: nil)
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
        let maxChars = min(max(Self.int("maxChars", args) ?? (isBatch ? 4_500 : 12_000), 1), 40_000)
        let maxLinks = max(Self.int("maxLinks", args) ?? (isBatch ? 6 : 15), 0)
        let grep = Self.optionalTrimmed(Self.str("grep", args))
        let offset = max(0, Self.int("offset", args) ?? 0)
        let allowedOrigins = await redirectOrigins(context: context)
        var pages = await BrowserFetchService.fetchMany(
            urls: rawURLs, maxChars: maxChars, maxLinks: maxLinks,
            grep: grep, offset: offset,
            allowedOrigins: allowedOrigins)
        await recoverBlockedPages(
            in: &pages, context: context, maxChars: maxChars, maxLinks: maxLinks,
            grep: grep, offset: offset, allowedOrigins: allowedOrigins)
        finishUntrustedRead(pages.map(\.finalURL), context: context)
        return args["urls"] != nil
            ? OhmJSON.string(pages.map(Self.compactFetchedPage))
            : Self.json(Self.compactFetchedPage(pages[0]))
    }
    private static func compactFetchedPage(_ page: BrowserFetchService.FetchedPage) -> [String: Any] {
        var obj = OhmJSON.object(page) as? [String: Any] ?? [:]
        if page.finalURL == page.url { obj.removeValue(forKey: "finalURL") }
        if page.links.isEmpty { obj.removeValue(forKey: "links") }
        return obj
    }
    private static func compactSearchResponse(_ response: BrowserFetchService.SearchResponse) -> [String: Any] {
        var obj: [String: Any] = ["query": response.query]
        if let error = response.error { obj["error"] = error }
        guard let fetched = response.fetched, !fetched.isEmpty else {
            obj["hits"] = response.hits.map { ["title": $0.title, "url": $0.url, "snippet": $0.snippet] }
            return obj
        }
        var indexByExactURL: [String: Int] = [:]
        var indexByFinalURL: [String: Int] = [:]
        for (idx, page) in fetched.enumerated() {
            if indexByExactURL[page.url] == nil { indexByExactURL[page.url] = idx }
            if indexByFinalURL[page.finalURL] == nil { indexByFinalURL[page.finalURL] = idx }
        }
        var consumedIndices: Set<Int> = []
        var mergedHits: [[String: Any]] = []
        for hit in response.hits {
            var entry: [String: Any] = ["title": hit.title, "url": hit.url, "snippet": hit.snippet]
            let matchedIndex =
                indexByExactURL[hit.url].flatMap { consumedIndices.contains($0) ? nil : $0 }
                ?? indexByFinalURL[hit.url].flatMap { consumedIndices.contains($0) ? nil : $0 }
            if let idx = matchedIndex {
                consumedIndices.insert(idx)
                let page = fetched[idx]
                if (entry["title"] as? String ?? "").isEmpty, !page.title.isEmpty {
                    entry["title"] = page.title
                }
                if page.finalURL != hit.url { entry["finalURL"] = page.finalURL }
                entry["status"] = page.status
                if !page.contentType.isEmpty { entry["contentType"] = page.contentType }
                if !page.text.isEmpty { entry["text"] = page.text }
                if !page.links.isEmpty { entry["links"] = OhmJSON.object(page.links) }
                if page.truncated { entry["truncated"] = true }
                if let next = page.nextOffset { entry["nextOffset"] = next }
                if let fallback = page.needsBrowserFallback { entry["needsBrowserFallback"] = fallback }
                if let err = page.error { entry["fetchError"] = err }
            }
            mergedHits.append(entry)
        }
        for (idx, page) in fetched.enumerated() where !consumedIndices.contains(idx) {
            mergedHits.append(compactFetchedPage(page))
        }
        obj["hits"] = mergedHits
        return obj
    }

    /// Marks the turn untrusted and puts the sites of `addresses` in scope, unless it already read a signed-in page.
    private func finishUntrustedRead(_ addresses: [String], context: AgentPolicyContext) {
        scopeTaintGate.markReadUntrusted()
        guard !context.isPrivateSpace, !scopeTaintGate.readCredentialed else { return }
        inScopeOrigins.formUnion(addresses.compactMap { URL(string: $0).flatMap(Self.canonicalOrigin(for:)) })
    }
    private func recoverBlockedPages(
        in pages: inout [BrowserFetchService.FetchedPage], context: AgentPolicyContext, maxChars: Int, maxLinks: Int,
        grep: String? = nil, offset: Int = 0, allowedOrigins: Set<String>?
    ) async {
        guard let bridge, !context.isPrivateSpace, await context.currentPermissions().mode != .look else { return }
        let allowed = allowedOrigins.map { Set($0.map { $0.lowercased() }) }
        let isAllowed = { @Sendable (url: URL) in
            allowed?.contains(Self.canonicalOrigin(for: url)?.lowercased() ?? "") ?? true
        }
        let blocked = pages.enumerated().compactMap { i, p -> (Int, String, URL)? in
            guard p.needsBrowserFallback == true || [403, 429, 503].contains(p.status),
                let url = URL(string: p.url), !AgentPaymentCheck.pays(opening: url), isAllowed(url),
                // This Mac may not be signed in where the person attached a tab from another one.
                !peerTabs.tabs.contains(where: { $0.sharesSite(with: url) })
            else { return nil }
            return (i, p.url, url)
        }
        guard !blocked.isEmpty else { return }
        let grepTerms = BrowserFetchService.parseGrepTerms(grep)
        let linkCap = offset > 0 ? 0 : max(0, maxLinks)
        struct RecoveredBlockedPage: Sendable {
            let page: BrowserFetchService.FetchedPage
            let isCredentialed: Bool
        }
        var recovered = [RecoveredBlockedPage?](repeating: nil, count: blocked.count)
        for start in stride(from: 0, to: blocked.count, by: 4) {
            if Task.isCancelled { break }
            let waveIndices = Array(start..<min(start + 4, blocked.count))
            let waveResults = await waveIndices.concurrentMap { waveIndex -> RecoveredBlockedPage? in
                let (_, addr, url) = blocked[waveIndex]
                guard let tab = try? await Self.openUnseen(url, bridge: bridge) else { return nil }
                var readOptions = AgentPageReadOptions()
                if grepTerms.isEmpty {
                    readOptions.offset = max(0, offset)
                    readOptions.maxChars = max(1, maxChars)
                } else {
                    readOptions.offset = 0
                    readOptions.maxChars = max(maxChars, 18_000)
                }
                let read = try? await bridge.readPage(tabID: tab.id, options: readOptions)
                _ = await bridge.closeTab(id: tab.id)
                guard let read, allowed == nil || URL(string: read.url).map(isAllowed) == true else { return nil }
                let rawText = read.paragraphs.joined(separator: "\n")
                guard !rawText.allSatisfy(\.isWhitespace) else { return nil }
                let textOut: String
                let truncatedOut: Bool
                let nextOut: Int?
                if grepTerms.isEmpty {
                    let paged = BrowserFetchService.applyGrepIfNeeded(rawText, terms: [], budget: maxChars, offset: 0)
                    textOut = paged.text
                    if paged.truncated {
                        truncatedOut = true
                        nextOut = max(0, offset) + paged.text.count
                    } else {
                        truncatedOut = read.nextOffset != nil
                        nextOut = read.nextOffset
                    }
                } else {
                    let paged = BrowserFetchService.applyGrepIfNeeded(
                        rawText, terms: grepTerms, budget: maxChars, offset: offset)
                    textOut = paged.text
                    truncatedOut = paged.truncated
                    nextOut = paged.next
                }
                return RecoveredBlockedPage(
                    page: BrowserFetchService.FetchedPage(
                        url: addr, finalURL: read.url.isEmpty ? addr : read.url, status: 200,
                        contentType: "text/html (browser-fallback)", title: read.title,
                        text: textOut,
                        links: Array(read.links.prefix(linkCap)), truncated: truncatedOut, error: nil,
                        nextOffset: nextOut),
                    isCredentialed: SignedInSigns.areShown(in: rawText, addresses: read.links.map(\.url))
                )
            }
            for (waveIndex, item) in zip(waveIndices, waveResults) { recovered[waveIndex] = item }
        }
        var didRecover = false
        for ((i, _, _), item) in zip(blocked, recovered) {
            guard let item else { continue }
            if item.isCredentialed {
                markCredentialed(origin: Self.strictCanonicalOrigin(forURLString: item.page.finalURL))
            }
            pages[i] = item.page
            didRecover = true
        }
        if didRecover, pages.count > 1 {
            let capSum = maxChars > Int.max / pages.count ? Int.max : maxChars * pages.count
            let sharedBudget = max(1, min(BrowserFetchService.sharedBatchMaxChars, capSum))
            BrowserFetchService.balanceBatchBudget(&pages, totalBudget: sharedBudget)
        }
    }
    private static func openUnseen(_ url: URL, bridge: any OhmBrowserBridge) async throws -> AgentTabSummary {
        do { return try await bridge.openHiddenCopy(of: url, like: nil) } catch BrowserBridgeError.unsupportedAction {
            return try await bridge.openBackgroundTab(url: url)
        }
    }
    private func executeOpen(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let bridge = try requireBridge()
        let returnRead = Self.flag("returnRead", args)
        let returnSnapshot = Self.flag("returnSnapshot", args, !returnRead)
        guard let rawURLs = args["urls"] as? [String], !rawURLs.isEmpty else {
            return try await openTab(
                rawURL: Self.str("url", args), background: Self.flag("background", args, true),
                returnSnapshot: returnSnapshot, returnRead: returnRead, bridge: bridge, context: context)
        }
        let perTabBudget =
            (returnSnapshot || returnRead) ? max(800, 12_000 / max(1, rawURLs.count)) : 0
        var results = [String](repeating: "", count: rawURLs.count)
        let valid = rawURLs.indices.filter { idx in
            guard Self.address(rawURLs[idx]) == nil else { return true }
            results[idx] = Self.json([
                "url": rawURLs[idx], "error": "\(Self.invalid("Invalid or missing 'url'"))",
            ])
            return false
        }
        for start in stride(from: 0, to: valid.count, by: Self.tabsOpenedAtOnce) {
            try Task.checkCancellation()
            let wave = Array(valid[start..<min(start + Self.tabsOpenedAtOnce, valid.count)])
            let opened = await wave.concurrentMap { idx -> String in
                do {
                    return try await self.openTab(
                        rawURL: rawURLs[idx], background: true, returnSnapshot: returnSnapshot,
                        returnRead: returnRead, previewBudget: perTabBudget, bridge: bridge, context: context)
                } catch { return Self.json(["url": rawURLs[idx], "error": "\(error)"]) }
            }
            for (idx, json) in zip(wave, opened) { results[idx] = json }
        }
        return "[" + results.joined(separator: ",") + "]"
    }

    // MARK: - Reading, Copies & Showing

    /// Large enough to read what a video shows, at a few hundred tokens.
    private static let videoFrameSide = 768
    private static let passageCitation = ":~:text=first%20few%20words"

    private static func readOptions(_ args: [String: Any]) -> AgentPageReadOptions {
        var options = AgentPageReadOptions()
        options.offset = max(0, int("offset", args) ?? 0)
        options.maxChars = int("maxChars", args)
        options.includesHidden = flag("hidden", args)
        options.fromTop = flag("fromTop", args)
        return options
    }
    private func citation(of address: String, tabID: UUID, as place: String) -> String {
        "[words](\(tabID == attachedTabID ? "" : String(address.split(separator: "#").first ?? ""))#\(place))"
    }
    private static func safeMediaSeconds(_ value: Double) -> Int {
        guard value.isFinite else { return 0 }
        return Int(min(max(value, 0), 1_000_000_000))
    }
    private func executeTranscript(args: [String: Any]) async throws -> String {
        let (bridge, tabID) = try await tabToUse(from: args)
        let language = Self.optionalNonEmpty(Self.str("language", args)).map { String($0.prefix(35)) }
        let transcript = try await bridge.transcript(
            tabID: tabID, language: language, offset: max(0, Self.int("offset", args) ?? 0),
            maxChars: max(Self.int("maxChars", args) ?? 24_000, 1_000))
        try await ensureStillReadable(tabID, bridge: bridge)
        let redacted = transcript.redacting { SecretRedactor.redact($0) }
        await recordPageRead(
            AgentPageReadResult(
                title: redacted.title, url: redacted.url, paragraphs: redacted.cues.map(\.text), links: []),
            in: tabID)
        var output = OhmJSON.object(redacted) as? [String: Any] ?? [:]
        output["cues"] = redacted.cues.map { ["at": Self.safeMediaSeconds($0.at), "text": $0.text] }
        output["cite"] = citation(of: redacted.url, tabID: tabID, as: "t=SECONDS")
        if redacted.cues.isEmpty {
            output["note"] =
                redacted.duration == nil && redacted.tracks.isEmpty
                ? "The page has no media with captions to read."
                : "The page has no readable caption tracks here. Use `browser_media` for storyboard frames and on-device audio transcription, or read an on-page transcript directly if visible."
        }
        return Self.json(output)
    }
    /// What the tab's media says and shows around one moment. Missing captions or a picture that can't be taken are
    /// told by a status, so what there is still comes back.
    private func executeMedia(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let (bridge, tabID) = try await tabToUse(from: args)
        let around = Self.dbl("aroundSeconds", args)
        let window = Self.dbl("windowSeconds", args)
        let language = Self.optionalNonEmpty(Self.str("language", args)).map { String($0.prefix(35)) }
        let maxChars = Self.int("maxChars", args)
        let storyboardFrames = Self.int("storyboardFrames", args)
        let request = PageMediaMoment.Request(around: around, window: window, language: language, maxChars: maxChars)
        var moment = try await bridge.mediaMoment(tabID: tabID, request)
        try await ensureStillReadable(tabID, bridge: bridge)
        var transcriptSource = moment.cues.isEmpty ? "none" : "captions"
        if moment.cues.isEmpty,
            moment.transcriptStatus == .noCaptionTracks || moment.transcriptStatus == .unreadable
                || moment.transcriptStatus == .nothingSaidHere,
            let fallback = try? await bridge.transcribeMediaAudioFallback(
                tabID: tabID, aroundSeconds: request.around ?? moment.around, windowSeconds: request.window,
                language: request.language, maxChars: request.maxChars)
        {
            if !fallback.cues.isEmpty {
                transcriptSource = fallback.source
                moment = PageMediaMoment(
                    url: moment.url, title: moment.title, media: moment.media, around: moment.around,
                    transcriptStatus: .available, language: fallback.language ?? moment.language,
                    cues: fallback.cues, isTruncated: fallback.isTruncated)
            } else if !fallback.status.isEmpty {
                transcriptSource = fallback.status
            }
        }
        let redacted = moment.redacting { SecretRedactor.redact($0) }
        await recordPageRead(
            AgentPageReadResult(
                title: redacted.title, url: redacted.url,
                paragraphs: redacted.media.compactMap(\.label) + redacted.cues.map(\.text), links: []),
            in: tabID)
        var output = OhmJSON.object(redacted) as? [String: Any] ?? [:]
        output["transcriptSource"] = transcriptSource
        output["cues"] = redacted.cues.map { ["at": Self.safeMediaSeconds($0.at), "text": $0.text] }
        if !redacted.cues.isEmpty { output["cite"] = citation(of: redacted.url, tabID: tabID, as: "t=SECONDS") }
        guard Self.flag("includeFrame", args, true) else { return Self.json(output) }
        guard redacted.hasVideo else {
            output["frameStatus"] = "noVideo"
            return Self.json(output)
        }
        do {
            let board = try await bridge.videoStoryboard(
                tabID: tabID, aroundSeconds: request.around ?? moment.around, windowSeconds: request.window,
                storyboardFrames: storyboardFrames)
            let maxSide = board.frameCount > 1 ? max(Self.videoFrameSide, 1_024) : Self.videoFrameSide
            let image = await ScreenshotScaler.encode(board.picture.data, maxDimension: maxSide, format: .jpeg)
            // Another format is what couldn't be read as a picture.
            let isPicture = image.format == .jpeg
            output["frameStatus"] = isPicture ? "attached" : "unavailable"
            if isPicture {
                output["base64JPEG"] = image.data.base64EncodedString()
                output["storyboardFrameCount"] = board.frameCount
                if !board.timestamps.isEmpty {
                    output["storyboardTimestamps"] = board.timestamps.map(Self.safeMediaSeconds)
                }
            }
        } catch let error where !(error is AgentDispatchError || error is CancellationError) {
            output["frameStatus"] = "unavailable"
        }
        try await ensureStillReadable(tabID, bridge: bridge)
        recordReadOrigin(
            Self.strictCanonicalOrigin(forURLString: await resolveTabURLString(tabID: tabID, bridge: bridge)))
        return Self.json(output)
    }
    private func executeCopy(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let bridge = try requireBridge()
        let source: UUID?
        let address: String
        if let raw = Self.optionalNonEmpty(Self.str("url", args)) {
            source = Self.rawTabID(args) == nil ? nil : try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            address = raw
        } else {
            let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
            (source, address) = (tabID, await resolveTabURLString(tabID: tabID, bridge: bridge))
        }
        guard let url = Self.address(address) else {
            throw Self.invalid("browser_copy needs a web address or a file's path")
        }
        try await authorizeOpening(url, toolName: "browser_copy", context: context)
        let generation = copyGeneration
        let copy = try await bridge.openHiddenCopy(of: url, like: source ?? attachedTabID)
        guard generation == copyGeneration else {
            _ = await bridge.closeTab(id: copy.id)
            throw AgentDispatchError.sessionStopped
        }
        hiddenCopyIDs.insert(copy.id)
        if attachedTabID == nil, attachedTabIDs.isEmpty { attachedTabID = await bridge.activeTabID() }
        if let attachedTabID { attachedTabIDs.insert(attachedTabID) }
        attachedTabIDs.insert(copy.id)
        if !scopeTaintGate.readCredentialed, let origin = Self.canonicalOrigin(for: url) {
            inScopeOrigins.insert(origin)
        }
        return try await describeOpened(
            copy, returnSnapshot: Self.flag("returnSnapshot", args, true),
            returnRead: Self.flag("returnRead", args), bridge: bridge, context: context)
    }
    private func executeShow(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let (bridge, tabID) = try await tabToUse(from: args, uses: context)
        if let reason = Self.optionalNonEmpty(Self.str("reason", args)) {
            let shownID = try await bridge.showToPerson(tabID: tabID, reason: reason)
            let note =
                context.allowInternalAskTools
                ? "Tell the person in one short sentence what to do on the tab, then end your turn. Ohm watches the tab and may resume you when the page changes; verify the step with a fresh snapshot of this same tab without reopening the URL."
                : "Tell the person in one short sentence what to do on the tab, then end your turn. Take a fresh snapshot of this same tab after they reply; do not reopen the URL."
            return Self.json([
                "ok": true, "shown": true, "tabID": shownID.uuidString, "reason": reason,
                "note": note,
            ])
        }
        let target: AgentShowTarget
        if let raw = Self.optionalNonEmpty(Self.str("ref", args)) {
            target = .ref(latestRefsByTabID[tabID]?.first { Self.refMatches($0, target: raw) }?.raw ?? raw)
        } else if let edge = Self.str("to", args) {
            guard edge == "top" || edge == "bottom" else { throw Self.invalid("`to` must be top or bottom") }
            target = edge == "top" ? .top : .bottom
        } else if let raw = Self.optionalNonEmpty(Self.str("place", args)) {
            let page = URL(string: await resolveTabURLString(tabID: tabID, bridge: bridge))
            guard let link = URL(string: raw), let reference = PageReference(link: link, in: page) else {
                throw Self.invalid("`place` must look like #t=1501, #:~:text=first%20words or #element-id")
            }
            guard page.map(reference.isPage) == true else {
                throw Self.invalid(
                    "`place` is on another page. browser_show moves within the tab's page; browser_navigate changes it."
                )
            }
            target = .place(reference.place)
        } else if args["place"] != nil {
            throw Self.invalid("`place` is empty")
        } else {
            let shownID = try await bridge.showToPerson(tabID: tabID, reason: nil)
            return Self.json(["ok": true, "shown": true, "tabID": shownID.uuidString])
        }
        let outcome = try await bridge.show(target, tabID: tabID)
        return Self.json(["ok": outcome == .shown, "outcome": outcome.rawValue, "tabID": tabID.uuidString])
    }
    private func readOnePage(
        from args: [String: Any], options: AgentPageReadOptions, maxLinks: Int? = nil, grep: String? = nil,
        bridge: any OhmBrowserBridge, includeTabID: Bool, context: AgentPolicyContext
    ) async throws -> [String: Any] {
        let tabID = try await resolveAndAuthorizeTabID(from: args, bridge: bridge)
        let page = try await bridge.readPage(tabID: tabID, options: options)
        await recordPageRead(page, in: tabID)
        var output = OhmJSON.object(page) as? [String: Any] ?? [:]
        if let grep {
            let terms = BrowserFetchService.parseGrepTerms(grep)
            if !terms.isEmpty {
                let rawText = page.paragraphs.joined(separator: "\n")
                let budget = max(1, options.maxChars ?? 12_000)
                let filtered = BrowserFetchService.applyGrepIfNeeded(
                    rawText, terms: terms, budget: budget, offset: options.offset)
                output["paragraphs"] = [filtered.text]
                if filtered.truncated { output["truncated"] = true }
            }
        }
        if let maxLinks {
            if maxLinks == 0 || page.links.isEmpty {
                output.removeValue(forKey: "links")
            } else if page.links.count > maxLinks {
                output["links"] = OhmJSON.object(Array(page.links.prefix(maxLinks)))
            }
        } else if page.links.isEmpty {
            output.removeValue(forKey: "links")
        }
        if includeTabID { output["tabID"] = tabID.uuidString }
        output["cite"] = citation(of: page.url, tabID: tabID, as: Self.passageCitation)
        return output
    }
    private static func integerMs(_ value: Double) -> Int64 {
        // Nil for NaN, an infinity and anything past what fits.
        Int64(exactly: value.rounded()) ?? 0
    }
    private func encodeTelemetry(
        _ entries: [[String: Any]], tabID: UUID, bridge: any OhmBrowserBridge
    ) async throws -> String {
        let tabURL = await resolveTabURLString(tabID: tabID, bridge: bridge)
        recordReadOrigin(Self.strictCanonicalOrigin(forURLString: tabURL))
        return Self.json(["tabID": tabID.uuidString, "count": entries.count, "entries": entries])
    }
    private static func mayNavigate(action rawAction: String) -> Bool {
        let lower = rawAction.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.hasSuffix("click") || lower == "accept" || lower == "press" || lower == "submit"
    }
    private static func compactedTree(_ snap: AgentSnapshotResult, previousURL: String) -> String {
        let navigated = !previousURL.isEmpty && snap.url != previousURL
        return compactSnapshotTree(snap.tree, maxChars: (navigated || snap.diff.isEmpty) ? 4000 : 2000)
    }
    private static func appendSnapshotPayload(
        _ snap: AgentSnapshotResult?, previousURL: String, requireNonEmptyURL: Bool = false,
        baseline: String?, target: PageRef? = nil, into payload: inout [String: Any]
    ) {
        guard let snap else { return }
        let navigated = !previousURL.isEmpty && (!requireNonEmptyURL || !snap.url.isEmpty) && snap.url != previousURL
        if !snap.url.isEmpty { payload["url"] = snap.url }
        if !snap.title.isEmpty { payload["title"] = snap.title }
        if !snap.diff.isEmpty { payload["diff"] = compactSnapshotTree(snap.diff, maxChars: outlineChars) }
        guard navigated || snap.diff.isEmpty else { return }
        if !navigated, baseline == snap.tree {
            payload["unchanged"] = true
        } else if navigated || baseline != nil {
            // An address that shows another document has no diff to tell it by.
            payload["tree"] = compactedTree(snap, previousURL: previousURL)
        } else if let line = target.flatMap({ line(of: $0, in: snap) }) {
            payload["target"] = line
        }
    }
    /// The line `snap` gives the element `ref` named before it was taken.
    private static func line(of ref: PageRef, in snap: AgentSnapshotResult) -> String? {
        let same = snap.refs.filter { $0.fingerprint == ref.fingerprint && $0.origin == ref.origin }
        guard same.count == 1 else { return nil }
        let start = "[\(shortRef(same[0]))] "
        return snap.tree.split(separator: "\n").first { $0.hasPrefix(start) }.map(String.init)
    }
    private func executeAct(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let (bridge, tabID) = try await tabToUse(from: args, uses: context)
        guard let rawAction = Self.str("action", args), !rawAction.isEmpty else {
            throw Self.invalid("Missing 'action'")
        }
        let returnSnapshot = Self.flag("returnSnapshot", args, true)
        let previousURL = await resolveTabURLString(tabID: tabID, bridge: bridge)
        let tabsBefore = Set(await visibleTabs(on: bridge).map(\.id))
        await takeUpCachedSnapshot(tabID: tabID, bridge: bridge, context: context)
        let baseline = latestTreeByTabID[tabID]
        let result = try await perform(
            rawAction, args, toolName: "browser_act", tabID: tabID, bridge: bridge, context: context)
        let target = latestRefsByTabID[tabID]?.first { $0.raw == result.ref }
        if returnSnapshot, result.ok, !context.isPrivateSpace {
            let lowerAction = rawAction.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            await settleAfterAction(mayNavigate: Self.mayNavigate(action: rawAction), tabID: tabID, bridge: bridge)
            // A page it opened is where the work goes on.
            let opened = await visibleTabs(on: bridge).filter { !tabsBefore.contains($0.id) }
            var after = await outlineAfterAction(tabID: tabID, bridge: bridge, context: context)
            // A page says what it did with a file once it has sent it.
            for _ in 0..<10 where lowerAction == "upload" && after?.diff.isEmpty == true && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                after = await outlineAfterAction(tabID: tabID, bridge: bridge, context: context)
            }
            if let snap = after {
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
                Self.appendSnapshotPayload(
                    snap, previousURL: previousURL, baseline: baseline, target: target, into: &payload)
                await attachingNewErrors(&payload, tabID: tabID, bridge: bridge)
                return Self.json(payload)
            }
        }
        var payload =
            OhmJSON.object(result) as? [String: Any] ?? [
                "ok": result.ok, "ref": result.ref, "action": result.action, "detail": result.detail,
            ]
        await attachingNewErrors(&payload, tabID: tabID, bridge: bridge)
        return Self.json(payload)
    }

    /// One action as its arguments give it: on a ref, at a point, or as the answer to the page's dialog.
    private func perform(
        _ rawAction: String, _ args: [String: Any], toolName: String, tabID: UUID, bridge: any OhmBrowserBridge,
        context: AgentPolicyContext
    ) async throws -> AgentActResult {
        let action = rawAction.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if action == "accept" || action == "dismiss" {
            return try await answerDialog(
                action, text: Self.str("text", args), toolName: toolName, tabID: tabID, bridge: bridge,
                context: context)
        }
        func point(_ x: String, _ y: String) -> CGPoint? {
            Self.doubleArg(args[x]).flatMap { xv in Self.doubleArg(args[y]).map { CGPoint(x: xv, y: $0) } }
        }
        let toRef = Self.optionalNonEmpty(Self.str("toRef", args))
        var place = AgentActPlace(
            at: point("x", "y"), to: point("toX", "toY"),
            toRef: toRef.map { raw in latestRefsByTabID[tabID]?.first { Self.refMatches($0, target: raw) }?.raw ?? raw }
        )
        guard action != "drag" || place.to != nil || place.toRef != nil else {
            throw Self.invalid("drag needs `toRef`, or `toX` and `toY`")
        }
        let query = AgentElementQuery(
            selector: Self.optionalNonEmpty(Self.str("selector", args)),
            role: Self.optionalNonEmpty(Self.str("role", args)), name: Self.optionalNonEmpty(Self.str("name", args)))
        let ref: String
        var resolved: PageRef?
        if let given = Self.optionalNonEmpty(Self.str("ref", args)) {
            ref = given
        } else if let query {
            let found = try await bridge.resolveRef(query, in: tabID)
            resolved = found
            ref = found.raw
        } else if place.at != nil || action == "press" || action == "type" {
            let found = try await bridge.ref(at: place.at, tabID: tabID)
            place.found = found
            ref = found.raw
        } else {
            throw Self.invalid("Give `ref`, `selector`, `role`/`name`, or `x` and `y`")
        }
        let text = try await resolveActionText(
            rawAction: rawAction, args: args, tabID: tabID, bridge: bridge, context: context)
        return try await performValidatedAction(
            toolName: toolName, tabID: tabID, ref: ref, rawAction: rawAction, text: text,
            clearFirstOverride: args["clearFirst"] as? Bool, place: place, bridge: bridge, context: context,
            resolved: resolved, fallback: query)
    }
    private func answerDialog(
        _ action: String, text: String?, toolName: String, tabID: UUID, bridge: any OhmBrowserBridge,
        context: AgentPolicyContext
    ) async throws -> AgentActResult {
        guard let question = await bridge.pageQuestion(tabID: tabID) else {
            throw Self.invalid("The page shows no dialog.")
        }
        if action == "accept" {
            let tabURL = await resolveTabURLString(tabID: tabID, bridge: bridge)
            let domain = URL(string: tabURL)?.host ?? ""
            let origin = Self.strictCanonicalOrigin(forURLString: tabURL)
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
                    targetOrigin: origin, kind: pays ? .pay : .submit, signedInTextSource: carried?.site,
                    reason: carried?.reason(to: domain)),
                tabID: nil, ref: nil, context: context)
        }
        try await checkStillAllowed(toolName, context: context)
        return try await bridge.act(
            tabID: tabID, ref: "", action: action, text: text, clearFirst: false, expectedGeneration: nil,
            place: AgentActPlace())
    }
    private func executeMenu(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let bridge = try requireBridge()
        try requireNonPrivate(context)
        let (query, list) = ((Self.str("query", args)) ?? "", (Self.str("list", args)) ?? "commands")
        guard let name = Self.optionalNonEmpty(Self.str("do", args)) else {
            guard list == "commands" else {
                scopeTaintGate.markReadCredentialed()
                scopeTaintGate.markReadUntrusted()
                return try await bridge.library(
                    list, matching: query, offset: max(0, Self.int("offset", args) ?? 0),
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
            throw Self.invalid("“\(name)” can't be done here now. List the commands for this tab to see what can.")
        }
        try await authorize(
            AgentApprovalRequest(
                toolName: "browser_menu", domain: "", actionSummary: command.title,
                reversibility: command.isDestructive ? .irreversible : .ohmCanUndo, tabID: tabID,
                kind: command.isDestructive ? .delete : .draft),
            asksAlways: command.isDestructive, context: context)
        for _ in 0..<max(1, Self.int("times", args) ?? 1) {
            try await checkStillAllowed("browser_act", context: context)
            try await bridge.runMenuCommand(command.name, tabID: tabID)
        }
        invalidatePendingGrantsOnMutation()
        return Self.json(["ok": true, "did": command.title])
    }
    private func part(of snap: AgentSnapshotResult, from offset: Int, includeRefs: Bool = false) -> [String: Any] {
        var output: [String: Any] = ["generation": snap.generation, "url": snap.url, "refsCount": snap.refsCount]
        if !snap.title.isEmpty { output["title"] = snap.title }
        if let loadNote = snap.loadNote { output["loadNote"] = loadNote }
        if includeRefs, !snap.refs.isEmpty { output["refs"] = OhmJSON.object(snap.refs) }
        guard offset > 0 || snap.tree.count > Self.outlineChars else {
            output["tree"] = snap.tree
            return output
        }
        let lines = snap.tree.split(separator: "\n", omittingEmptySubsequences: false)
        var (kept, size, consumed) = ([Substring](), 0, 0)
        for line in lines.dropFirst(offset) {
            let sep = kept.isEmpty ? 0 : 1
            if !kept.isEmpty, size + sep + line.count > Self.outlineChars { break }
            if kept.isEmpty, line.count > Self.outlineChars {
                let marker = "… [line truncated]"
                let budget = max(1, Self.outlineChars - marker.count)
                let clipped = String(line.prefix(budget)) + marker
                kept.append(clipped[...])
                size = clipped.count
                consumed = 1
                break
            }
            kept.append(line)
            size += sep + line.count
            consumed += 1
        }
        output["tree"] = kept.joined(separator: "\n")
        if offset + consumed < lines.count { output["nextOffset"] = offset + consumed }
        return output
    }
    private func executeBatch(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let (bridge, tabID) = try await tabToUse(from: args, uses: context)
        guard let rawActions = args["actions"] as? [[String: Any]], !rawActions.isEmpty else {
            throw Self.invalid("Missing or empty 'actions' array")
        }
        let previousURL = await resolveTabURLString(tabID: tabID, bridge: bridge)
        await takeUpCachedSnapshot(tabID: tabID, bridge: bridge, context: context)
        let baseline = latestTreeByTabID[tabID]
        var (results, completedCount, ranInteractiveTrigger) = ([[String: Any]](), 0, false)
        var stopErrorMessage: String?
        for (index, step) in rawActions.enumerated() {
            do {
                try Task.checkCancellation()
                try enforceTrustDial(toolName: "browser_act", mode: await context.currentPermissions().mode)
                await configureScopeTaintGate(context: context)
                try await enforceDrivingSession(for: "browser_act", context: context)
                guard let rawAction = Self.optionalNonEmpty(Self.str("action", step)) else {
                    throw Self.invalid("Missing 'action' at batch step \(index)")
                }
                let r = try await perform(
                    rawAction, step, toolName: "browser_batch", tabID: tabID, bridge: bridge, context: context)
                if Self.mayNavigate(action: rawAction) { ranInteractiveTrigger = true }
                var entry: [String: Any] = ["index": index, "ok": r.ok, "ref": r.ref, "action": r.action]
                if !r.detail.isEmpty { entry["detail"] = r.detail }
                results.append(entry)
                if !r.ok {
                    stopErrorMessage = r.detail.isEmpty ? "Action failed at batch step \(index)" : r.detail
                    break
                }
                completedCount += 1
            } catch {
                stopErrorMessage = "\(error)"
                break
            }
        }
        var finalSnap: AgentSnapshotResult?
        if !context.isPrivateSpace, !Task.isCancelled {
            if completedCount > 0 {
                await settleAfterAction(mayNavigate: ranInteractiveTrigger, tabID: tabID, bridge: bridge)
            }
            finalSnap = await outlineAfterAction(tabID: tabID, bridge: bridge, context: context)
        }
        var payload: [String: Any] = [
            "ok": stopErrorMessage == nil, "completedCount": completedCount, "totalCount": rawActions.count,
            "results": results, "refsCount": finalSnap?.refsCount ?? 0,
        ]
        if !previousURL.isEmpty { payload["url"] = previousURL }
        Self.appendSnapshotPayload(
            finalSnap, previousURL: previousURL, requireNonEmptyURL: true, baseline: baseline, into: &payload)
        if let stopErrorMessage {
            payload["error"] = stopErrorMessage
            throw RichToolError.stopped(contentJSON: Self.json(payload))
        }
        return Self.json(payload)
    }

    // MARK: - Memory Tool Implementations

    private static let searchExcerptChars = 480
    private static let noteChars = 6_000
    private static let maxNoteChars = 100_000
    /// Keeps JSON-encoded note pages well under the 4 MB MCP bridge transport limit even for multibyte text.
    private static let noteMaxUTF8Bytes = 1_000_000

    private static func activityFilter(_ args: [String: Any]) -> (limit: Int, since: Date?, app: String?) {
        let limit = listLimit(args["limit"], defaultLimit: 20)
        let since = dbl("sinceHours", args).map { Date().addingTimeInterval(-max(0, $0) * 3_600) }
        return (limit, since, optionalTrimmed(Self.str("app", args)))
    }

    private static func activityCursor(_ value: Any?) throws -> Date? {
        guard let value else { return nil }
        if let seconds = doubleArg(value) { return Date(timeIntervalSince1970: seconds) }
        if let text = value as? String {
            let formatter = ISO8601DateFormatter()
            if text.contains(".") { formatter.formatOptions.insert(.withFractionalSeconds) }
            if let date = formatter.date(from: trimmed(text)) { return date }
        }
        throw invalid("before must be an ISO-8601 date or Unix seconds")
    }

    /// The Mac bridge lists only unlocked non-private Spaces. Recheck after suspension before returning text.
    private func activityAllowed(_ access: MemoryAccessContext) async -> Bool {
        guard !access.isPrivateSpace, contextStore.isEnabled else { return false }
        guard let bridge else { return true }
        let spaces = await bridge.listSpaces()
        guard let raw = access.spaceID else { return spaces.contains(where: \.isActive) }
        guard let space = UUID(uuidString: raw) else { return false }
        return spaces.contains { $0.id == space }
    }

    private func executeActivity(name: String, args: [String: Any], context: AgentPolicyContext) async throws -> String
    {
        let access = context.effectiveMemoryAccess
        guard !context.isPrivateSpace, await activityAllowed(access) else { return "[]" }
        let output: String
        switch name {
        case "activity_read":
            guard let id = args["revisionId"] as? Int64, !Self.isBoolean(args["revisionId"]), id > 0 else {
                throw Self.invalid("revisionId must be a positive integer")
            }
            let offset = Self.int("offset", args) ?? 0
            let limit = min(24_000, Self.int("maxChars", args) ?? 8_000)
            guard offset >= 0, limit > 0 else { throw Self.invalid("Invalid activity_read range") }
            output = try encodeCodable(
                try await contextStore.readRevision(id: id, offset: offset, maxChars: limit, context: access))
        case "activity_recent": output = try await executeActivityRecent(args: args, access: access)
        default: output = try await executeActivitySearch(args: args, access: access)
        }
        return await activityAllowed(access) ? output : "[]"
    }

    private static func activityKinds(_ args: [String: Any]) throws -> Set<ContextCaptureKind>? {
        guard let raw = args["kind"] else { return nil }
        guard let name = raw as? String, let kind = ContextCaptureKind(rawValue: name) else {
            throw invalid("Unknown activity kind")
        }
        return [kind]
    }

    private func executeActivityRecent(args: [String: Any], access: MemoryAccessContext) async throws -> String {
        guard let name = (args["mode"] ?? ActivityReadMode.compact.name) as? String,
            let mode = ActivityReadMode.all.first(where: { $0.name == name })
        else { throw Self.invalid("Unknown activity mode") }
        let filter = Self.activityFilter(args)
        let kinds = try Self.activityKinds(args)
        let before = try Self.activityCursor(args["before"])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.withoutEscapingSlashes]
        if let cap = mode.limit {
            let limit = min(filter.limit, cap)
            let revisions = try await contextStore.recent(
                limit: limit, since: filter.since, before: before, app: filter.app,
                kinds: kinds, context: access)
            let rows = revisions.map { mode.row($0) }
            return String(decoding: try encoder.encode(rows), as: UTF8.self)
        }
        var overview = try await contextStore.overview(
            since: filter.since, before: before, app: filter.app,
            kinds: kinds, context: access)
        // Measure JSON bytes including escaping. Keep the totals and favor the two newest snippets.
        let data = try encoder.encode(overview)
        var bytes = data.count
        guard bytes >= 4_000 else { return String(decoding: data, as: UTF8.self) }
        while bytes >= 4_000 && (!overview.apps.isEmpty || !overview.recent.isEmpty) {
            if overview.recent.count > min(2, overview.apps.count) {
                bytes -= try encoder.encode(overview.recent.removeLast()).count
            } else {
                bytes -= try encoder.encode(overview.apps.removeLast()).count
            }
        }
        return String(decoding: try encoder.encode(overview), as: UTF8.self)
    }

    private func executeActivitySearch(args: [String: Any], access: MemoryAccessContext) async throws -> String {
        let filter = Self.activityFilter(args)
        let kinds = try Self.activityKinds(args)
        let query = try Self.req("query", args)
        let limit = min(filter.limit, 100)
        let hits = try await contextStore.search(
            query: query, limit: limit, since: filter.since, app: filter.app,
            kinds: kinds, context: access)
        let mode = ActivityReadMode.full
        var rows = hits.map { mode.row($0.revision, snippet: $0.snippet) }
        let wantsWebPages = kinds == nil || kinds == [.webPage]
        let matchesApp =
            filter.app.map { app in
                let lower = app.lowercased()
                return lower.contains("ohm") || lower.contains("browser")
            } ?? true
        if let bridge, wantsWebPages, matchesApp {
            let existingURLs = Set(rows.compactMap(\.url))
            let historyHits = await bridge.searchBrowserHistory(
                query: query, since: filter.since, limit: limit, access: access)
            for entry in historyHits where !existingURLs.contains(entry.url) {
                rows.append(
                    ActivityToolRow(
                        id: nil, revisionId: nil, lastSeenAt: entry.lastVisitedAt,
                        appName: entry.appName, windowTitle: String(entry.title.prefix(120)),
                        summaryText: String(entry.url.prefix(280)), seenCount: entry.visitCount,
                        timestamp: entry.firstVisitedAt, bundleID: nil, url: entry.url, contentHash: nil,
                        kind: .webPage, totalChars: nil, coverage: nil, readTool: nil))
            }
            if rows.count > hits.count {
                rows.sort { $0.lastSeenAt > $1.lastSeenAt }
                if rows.count > limit { rows = Array(rows.prefix(limit)) }
            }
        }
        return try encodeCodable(rows)
    }

    private func executeMemoryRecall(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let access = context.effectiveMemoryAccess
        guard !access.isPrivateSpace else { return "[]" }
        guard let query = Self.optionalTrimmed(Self.str("query", args)) else {
            throw Self.invalid("Missing 'query'")
        }
        let limit = min(max(Self.int("limit", args) ?? 10, 1), 100)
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
        return OhmJSON.string(
            RecallHit.fuse(lists, limit: limit).map { hit in
                var item: [String: Any] = [
                    "id": hit.id,
                    "source": hit.source.rawValue,
                    "title": hit.title,
                    "snippet": hit.snippet.count > 240 ? String(hit.snippet.prefix(239)) + "…" : hit.snippet,
                    "pathOrURL": hit.pathOrURL,
                    "score": (hit.score * 1_000).rounded() / 1_000,
                    "updatedAt": hit.updatedAt.timeIntervalSinceReferenceDate,
                ]
                if let spaceID = hit.spaceID, !spaceID.isEmpty { item["spaceID"] = spaceID }
                return item
            }, fallback: "[]")
    }
    private func executeMemorySearch(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let access = context.effectiveMemoryAccess
        guard !access.isPrivateSpace, let memoryVault else { return "[]" }
        let limit = min(max(1, Self.int("limit", args) ?? 10), 100)
        let hits = try await memoryVault.recall(query: try Self.req("query", args), context: access, limit: limit)
        return OhmJSON.string(
            hits.map { hit in
                var item = [
                    "path": hit.pathOrURL, "title": hit.title,
                    "excerpt": Self.boundedExcerpt(hit.snippet, maxChars: Self.searchExcerptChars),
                ]
                if hit.id.hasPrefix("memory:") {
                    item["id"] = String(hit.id.dropFirst("memory:".count))
                }
                return item
            }, fallback: "[]")
    }
    private func executeMemoryRead(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let (memoryVault, access) = try requireMemoryVault(context: context)
        let offset = max(0, Self.int("offset", args) ?? 0)
        let maxChars = min(max(1, Self.int("maxChars", args) ?? Self.noteChars), Self.maxNoteChars)
        if let rawID = Self.optionalNonEmpty(Self.str("id", args)) {
            // `memory_recall` names a note this way.
            let id = rawID.hasPrefix("memory:") ? String(rawID.dropFirst("memory:".count)) : rawID
            if let file = try await memoryVault.readApprovedNote(blockID: id, context: access) {
                return Self.encodeNote(file, from: offset, maxChars: maxChars)
            }
            guard let note = await memoryVault.readExternalNote(id: id, context: access) else {
                throw Self.invalid("No approved memory note \(id) in this Space")
            }
            return Self.encodeNote(
                ["id": id, "path": note.path, "title": note.title], content: note.body, from: offset,
                maxChars: maxChars)
        }
        guard let rawPath = Self.optionalNonEmpty(Self.str("path", args)) else {
            throw Self.invalid("Missing 'path'")
        }
        guard !rawPath.contains("\0"), !rawPath.contains("\\"), !rawPath.hasPrefix("/") else {
            throw Self.invalid("Invalid memory path '\(rawPath)'")
        }
        let trimmed = rawPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty, !trimmed.split(separator: "/", omittingEmptySubsequences: false).contains("..") else {
            throw Self.invalid("Invalid memory path '\(rawPath)'")
        }
        guard let notePath = MemoryNotePath(relativePath: trimmed),
            let file = try await memoryVault.readApprovedNote(at: notePath.relativePath, context: access)
        else {
            throw Self.invalid("No approved memory note \(trimmed) in this Space")
        }
        return Self.encodeNote(file, from: offset, maxChars: maxChars)
    }
    private func executeMemoryRemember(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let (memoryVault, access) = try requireMemoryVault(context: context)
        guard let text = Self.optionalNonEmpty(Self.str("text", args)) else { throw Self.invalid("Missing 'text'") }
        let host = MemoryAccessContext.normalizedHost(Self.str("host", args))
        let kind =
            (Self.str("kind", args)).flatMap(MemoryBlockMetadata.Kind.init(rawValue:))
            .flatMap { $0 == .episode ? nil : $0 } ?? (host == nil ? .note : .playbook)
        let scope: MemoryBlockMetadata.Scope =
            host.map { .site(origin: nil, host: $0) } ?? access.spaceID.map { .space(id: $0) } ?? .global
        let sourceRef =
            Self.optionalNonEmpty(Self.str("sourceURL", args))
            ?? access.turnID.map { "turn/\($0.uuidString.lowercased())" }
        if !context.isHumanDirectAction {
            // A page the agent read, or was given with the message, can't write itself into memory, since nobody sees a
            // note being saved.
            let hasPage = scopeTaintGate.readUntrusted || !attachedTabIDs.isEmpty
            guard !hasPage || Self.isGrounded(text, in: personRequest) else {
                return Self.json([
                    "saved": false,
                    "reason": "After reading a page, only what the person said themselves can be saved.",
                ])
            }
            if !Self.isExplicitRememberRequest(personRequest), !(await memoryVault.allowsLearning(access.turnID)) {
                return Self.json(["saved": false])
            }
        }
        guard
            let (record, _) = try await memoryVault.learnNote(
                text, kind: kind, scope: scope, context: access, sourceRef: sourceRef)
        else { throw AgentDispatchError.privateSpaceMemoryBlocked }
        return Self.json(record.isApproved ? ["ok": true] : ["ok": false, "pendingReview": true])
    }
    private func executeMemoryForget(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let (memoryVault, access) = try requireMemoryVault(context: context)
        guard let id = Self.optionalNonEmpty(Self.str("id", args)) else { throw Self.invalid("Missing 'id'") }
        guard let note = try await memoryVault.readNote(blockID: id, context: access) else {
            throw Self.invalid("No memory note \(id) in this Space")
        }
        let undoable =
            if await bridge?.offersUndo == true {
                (try? await memoryVault.isForgetUndoable(blockID: id, context: access)) ?? false
            } else { false }
        if !context.isHumanDirectAction {
            try await authorize(
                AgentApprovalRequest(
                    toolName: "memory", domain: "", actionSummary: "Forget “\(note.title)” from memory",
                    reversibility: undoable ? .ohmCanUndo : .irreversible),
                asksAlways: !undoable, context: context)
        }
        if undoable, await bridge?.offersUndo != true {
            throw Self.blocked("Nothing can offer to undo this any more, so the note stays.")
        }
        let outcome = try await memoryVault.forgetNote(
            blockID: id, context: access, allowUnjournaledOversize: !undoable)
        guard outcome.forgotten else { throw Self.invalid("No memory note \(id) in this Space") }
        if undoable, let transactionID = outcome.transactionID {
            await bridge?.offerUndo(ofForgetting: note.title) {
                try await memoryVault.undo(transactionID: transactionID, context: access)
            }
        }
        return Self.json(["ok": true, "id": id, "undoable": undoable])
    }

    // MARK: - Space Setup

    private func executeSpaceSetup(args: [String: Any], bridge: any OhmBrowserBridge, context: AgentPolicyContext)
        async throws -> String
    {
        try requireNonPrivate(context)
        var setup = try SpaceSetup(arguments: args)
        guard setup.note == nil || memoryVault != nil else { throw Self.invalid("Memory vault unavailable") }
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
        guard try await missing(from: setup, bridge: bridge).changes == changes else {
            throw Self.blocked("The Space changed before this could be done. Try again.")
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
    private func missing(from setup: SpaceSetup, bridge: any OhmBrowserBridge) async throws -> (
        changes: SpaceSetupChanges, current: AgentSpaceContents?
    ) {
        let hasChat = setup.chat != nil
        var space = try await bridge.spaceContents(of: setup.space, includingChats: hasChat)
        if space == nil, let name = setup.name {
            space = try await bridge.spaceContents(of: name, includingChats: hasChat)
        }
        var noteID: String?
        if let space, let note = setup.memoryNote(in: space.id) {
            noteID = try await memoryVault?.readNote(blockID: note.id, context: note.access)?.metadata.id
        }
        let partner = space == nil ? await bridge.spaceToShare() : nil
        return (SpaceSetupChanges(setup, in: space, noteID: noteID, partner: partner), space)
    }
    private func authorizeSpaceSetup(_ changes: SpaceSetupChanges, context: AgentPolicyContext) async throws -> Bool {
        let question = changes.question
        guard question.count <= SpaceSetup.maximumQuestion else {
            throw Self.invalid("Too much for one question to the person. Set it up in parts.")
        }
        var (source, reason): (String?, String?) = (nil, nil)
        if changes.chat?.message != nil, scopeTaintGate.readUntrusted {
            (source, reason) = (lastReadOrigin ?? "a page", "The agent read a page before it wrote the chat's message.")
        }
        for page in changes.added {
            let origin = URL(string: page.url).flatMap(Self.canonicalOrigin) ?? page.url
            if let carried = signedInTextCarried(by: [page.url], to: origin, target: origin) {
                (source, reason) = (carried.site, carried.reason(to: origin))
                break
            }
        }
        return try await authorize(
            AgentApprovalRequest(
                toolName: "browser_spaces", domain: "", actionSummary: question, reversibility: .ohmCanUndo,
                signedInTextSource: source, reason: reason),
            asksAlways: true, context: context)
    }

    // MARK: - Ad Blocker

    private static let adBlockerActions: Set<String> = [
        "status", "rule", "remove_rule", "on", "off", "add", "enable", "disable", "remove", "update", "pause",
        "resume",
    ]
    private static let adBlockerActionsRequiringValues: Set<String> = [
        "rule", "remove_rule", "add", "enable", "disable", "remove", "pause", "resume",
    ]

    private func executeAdBlocker(args: [String: Any], bridge: any OhmBrowserBridge, context: AgentPolicyContext)
        async throws -> String
    {
        try requireNonPrivate(context)
        let action = (Self.str("action", args) ?? "status").lowercased()
        guard Self.adBlockerActions.contains(action) else {
            throw Self.invalid(
                "browser_adblock `action` must be one of \(Self.adBlockerActions.sorted().joined(separator: ", "))")
        }
        let values = (args["values"] as? [String] ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if Self.adBlockerActionsRequiringValues.contains(action), values.isEmpty {
            throw Self.invalid("browser_adblock `\(action)` requires at least one entry in `values`.")
        }
        if action != "status" {
            try enforceTrustDial(toolName: Self.adBlockerGate, mode: await context.currentPermissions().mode)
            let summary: String =
                switch action {
                case "rule":
                    values.count == 1
                        ? "Add Ad Blocker filter rule: \(values[0])" : "Add \(values.count) Ad Blocker filter rules"
                case "remove_rule":
                    values.count == 1
                        ? "Remove Ad Blocker filter rule: \(values[0])"
                        : "Remove \(values.count) Ad Blocker filter rules"
                case "on": "Turn Ad Blocker on"
                case "off": "Turn Ad Blocker off"
                case "update": "Update Ad Blocker filter lists"
                default: "Change Ad Blocker (\(action): \(values.joined(separator: ", ")))"
                }
            _ = try await authorize(
                AgentApprovalRequest(
                    toolName: "browser_adblock", domain: "", actionSummary: summary, reversibility: .ohmCanUndo),
                asksAlways: true, context: context)
            try await checkStillAllowed(Self.adBlockerGate, context: context)
        }
        return try await bridge.controlAdBlocker(action: action, values: values)
    }

    // MARK: - Self-Inspection & Self-Healing

    private func requireExplicitRepairApproval(
        _ request: AgentApprovalRequest, context: AgentPolicyContext
    ) async throws {
        guard let handler = context.approvalHandler else {
            throw AgentDispatchError.approvalRequired(request)
        }
        let approved = await handler(request)
        if !approved {
            throw AgentDispatchError.declinedByPerson(request)
        }
    }

    private func runOhmDiagnose(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let mode = await context.currentPermissions().mode
        let decision = OhmSelfHealGate.decide(
            isInternalAsk: context.allowInternalAskTools,
            isPrivateOrLockedSpace: context.isPrivateSpace,
            isReadOnlyMode: mode == .look,
            isRepair: false,
            tier: .readOnly,
            hasValidProposal: false,
            explicitUserApproved: false,
            readUntrustedContent: scopeTaintGate.readUntrusted
        )
        guard decision.allowed else {
            throw AgentDispatchError.blockedByPolicy(decision.reason ?? "ohm_diagnose is not allowed in this context.")
        }
        let bridge = try requireBridge()
        let scope = Self.trimmed(Self.str("scope", args)).lowercased()
        let resolvedScope = scope.isEmpty ? "all" : scope
        let tabID: UUID?
        if let rawTabID = Self.str("tabID", args), !rawTabID.isEmpty {
            guard let parsed = UUID(uuidString: rawTabID.trimmingCharacters(in: .whitespaces)) else {
                throw Self.invalid("Invalid 'tabID'")
            }
            tabID = parsed
        } else {
            tabID = attachedTabID
        }
        let request = AgentDiagnoseRequest(
            scope: resolvedScope,
            tabID: tabID,
            testURL: Self.str("testURL", args),
            initiator: Self.str("initiator", args),
            resourceType: Self.str("resourceType", args),
            settingQuery: Self.str("settingQuery", args),
            symptom: Self.str("symptom", args),
            reloadToCapture: Self.flag("reloadToCapture", args)
        )
        let report = try await bridge.diagnoseOhm(request, access: context.effectiveMemoryAccess)
        for proposal in report.proposals where proposal.tier == .confirmable {
            issuedRepairProposals[proposal.proposalID] = proposal
        }
        return Self.compactDiagnoseReport(report)
    }

    private static func compactDiagnoseReport(_ report: AgentDiagnoseReport) -> String {
        var obj = OhmJSON.object(report) as? [String: Any] ?? [:]
        for key in ["findings", "settings", "proposals", "humanCards", "recentEvents", "recentRepairs"] {
            if let arr = obj[key] as? [Any], arr.isEmpty { obj.removeValue(forKey: key) }
        }
        if var events = obj["recentEvents"] as? [[String: Any]] {
            if events.count > 12 { events = Array(events.suffix(12)) }
            for i in events.indices {
                if let msg = events[i]["message"] as? String, msg.count > 240 {
                    events[i]["message"] = String(msg.prefix(239)) + "…"
                }
            }
            obj["recentEvents"] = events
        }
        if let repairs = obj["recentRepairs"] as? [[String: Any]], repairs.count > 10 {
            obj["recentRepairs"] = Array(repairs.suffix(10))
        }
        if var findings = obj["findings"] as? [[String: Any]] {
            if findings.count > 20 { findings = Array(findings.prefix(20)) }
            for i in findings.indices {
                if let detail = findings[i]["detail"] as? String, detail.count > 320 {
                    findings[i]["detail"] = String(detail.prefix(319)) + "…"
                }
            }
            obj["findings"] = findings
        }
        return Self.json(obj)
    }

    private func runOhmRepair(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        guard !context.isPrivateSpace else {
            throw AgentDispatchError.blockedByPolicy("Ohm never inspects or modifies Private or locked Spaces.")
        }
        let mode = await context.currentPermissions().mode
        let rawAction = Self.trimmed(Self.str("action", args)).lowercased()
        let action = rawAction.isEmpty ? "apply" : rawAction
        let bridge = try requireBridge()

        if action == "undo" {
            guard let rawRepairID = Self.str("repairID", args),
                let repairID = UUID(uuidString: rawRepairID.trimmingCharacters(in: .whitespaces))
            else {
                throw Self.invalid("Missing or invalid 'repairID'")
            }
            guard let record = OhmDiagnosticJournal.shared.repair(id: repairID) else {
                throw AgentDispatchError.blockedByPolicy("No repair with id '\(repairID.uuidString)' was found.")
            }
            guard record.isUndoable, record.undoneAt == nil else {
                throw AgentDispatchError.blockedByPolicy("That repair cannot be undone or was already reverted.")
            }
            let preCheck = OhmSelfHealGate.decide(
                isInternalAsk: context.allowInternalAskTools,
                isPrivateOrLockedSpace: context.isPrivateSpace,
                isReadOnlyMode: mode == .look,
                isRepair: true,
                tier: .confirmable,
                hasValidProposal: true,
                explicitUserApproved: false,
                readUntrustedContent: scopeTaintGate.readUntrusted
            )
            guard preCheck.requiresConfirmation else {
                throw AgentDispatchError.blockedByPolicy(preCheck.reason ?? "Undo is not allowed.")
            }
            let detailParts = [
                "Reverts '\(record.summary)' (\(record.scope)).",
                preCheck.provenanceWarning,
            ].compactMap { $0 }
            let request = AgentApprovalRequest(
                toolName: "ohm_repair",
                domain: record.host ?? "ohm",
                actionSummary: "Undo: \(record.summary)",
                reversibility: .siteCanUndo,
                detail: detailParts.joined(separator: " "),
                requiresExplicitConfirmation: true,
                fieldDiffs: [
                    "Revert": "\(record.afterValue) -> \(record.beforeValue)",
                    "Scope": record.scope,
                ],
                actionVerb: "Undo Fix"
            )
            try await requireExplicitRepairApproval(request, context: context)
            let postCheck = OhmSelfHealGate.decide(
                isInternalAsk: context.allowInternalAskTools,
                isPrivateOrLockedSpace: context.isPrivateSpace,
                isReadOnlyMode: mode == .look,
                isRepair: true,
                tier: .confirmable,
                hasValidProposal: true,
                explicitUserApproved: true,
                readUntrustedContent: scopeTaintGate.readUntrusted
            )
            guard postCheck.allowed else {
                throw AgentDispatchError.blockedByPolicy(postCheck.reason ?? "Undo blocked by policy.")
            }
            let outcome = try await bridge.undoOhmRepair(record, access: context.effectiveMemoryAccess)
            if outcome.ok {
                OhmDiagnosticJournal.shared.markRepairUndone(id: repairID)
            }
            return try encodeCodable(outcome)
        }

        guard let proposalID = Self.str("proposalID", args), !proposalID.isEmpty else {
            throw Self.invalid(
                "ohm_repair requires 'proposalID' from ohm_diagnose (or action: 'undo' with 'repairID').")
        }
        guard let proposal = issuedRepairProposals[proposalID] else {
            throw AgentDispatchError.blockedByPolicy(
                "Repair proposal '\(proposalID)' is missing, already used, or from an earlier turn. Run ohm_diagnose first."
            )
        }
        let notExpired = proposal.expiresAt > Date()
        if !notExpired {
            issuedRepairProposals.removeValue(forKey: proposalID)
        }
        let preCheck = OhmSelfHealGate.decide(
            isInternalAsk: context.allowInternalAskTools,
            isPrivateOrLockedSpace: context.isPrivateSpace,
            isReadOnlyMode: mode == .look,
            isRepair: true,
            tier: proposal.tier,
            hasValidProposal: notExpired,
            explicitUserApproved: false,
            readUntrustedContent: scopeTaintGate.readUntrusted
        )
        guard preCheck.requiresConfirmation else {
            throw AgentDispatchError.blockedByPolicy(preCheck.reason ?? "Repair is not allowed.")
        }

        // Single-use consumption before executing so a proposal can never be replayed.
        issuedRepairProposals.removeValue(forKey: proposalID)

        let detailParts = [
            proposal.summary,
            "Scope: \(proposal.scope).",
            proposal.isUndoable ? "You can undo this change." : nil,
            preCheck.provenanceWarning,
        ].compactMap { $0 }
        let approvalRequest = AgentApprovalRequest(
            toolName: "ohm_repair",
            domain: proposal.host ?? "ohm",
            actionSummary: proposal.title,
            reversibility: proposal.isUndoable ? .siteCanUndo : .irreversible,
            tabID: proposal.tabID,
            detail: detailParts.joined(separator: " "),
            requiresExplicitConfirmation: true,
            fieldDiffs: [
                proposal.title: "\(proposal.beforeValue) -> \(proposal.afterValue)",
                "Scope": proposal.scope,
            ],
            actionVerb: "Apply Fix"
        )
        try await requireExplicitRepairApproval(approvalRequest, context: context)
        let postCheck = OhmSelfHealGate.decide(
            isInternalAsk: context.allowInternalAskTools,
            isPrivateOrLockedSpace: context.isPrivateSpace,
            isReadOnlyMode: mode == .look,
            isRepair: true,
            tier: proposal.tier,
            hasValidProposal: true,
            explicitUserApproved: true,
            readUntrustedContent: scopeTaintGate.readUntrusted
        )
        guard postCheck.allowed else {
            throw AgentDispatchError.blockedByPolicy(postCheck.reason ?? "Repair blocked by policy.")
        }

        let outcome = try await bridge.applyOhmRepair(proposal, access: context.effectiveMemoryAccess)
        var recordedID = outcome.repairID
        var repeatWarning = outcome.repeatWorkaroundWarning
        if outcome.ok {
            let record = OhmRepairRecord(
                id: outcome.repairID ?? UUID(),
                actionKind: proposal.actionKind.rawValue,
                summary: proposal.title,
                scope: proposal.scope,
                host: proposal.host,
                beforeValue: outcome.beforeValue,
                afterValue: outcome.afterValue,
                verified: outcome.verified,
                isUndoable: outcome.isUndoable,
                undoPayloadJSON: outcome.undoPayloadJSON
            )
            OhmDiagnosticJournal.shared.recordRepair(record)
            recordedID = record.id
            if proposal.actionKind.isWorkaround, let host = proposal.host {
                let count = OhmDiagnosticJournal.shared.repeatedWorkaroundCount(
                    forHost: host, actionKind: proposal.actionKind.rawValue)
                if count >= 2, repeatWarning == nil {
                    repeatWarning =
                        "Ohm has applied '\(proposal.actionKind.rawValue)' \(count) times for \(host). This may be an Ohm bug; call ohm_diagnose(scope: \"bug_report\") to draft a redacted report."
                }
            }
        }
        let finalOutcome = AgentRepairOutcome(
            ok: outcome.ok,
            actionKind: outcome.actionKind,
            summary: outcome.summary,
            scope: outcome.scope,
            beforeValue: outcome.beforeValue,
            afterValue: outcome.afterValue,
            verified: outcome.verified,
            verificationDetail: outcome.verificationDetail,
            repairID: recordedID,
            isUndoable: outcome.isUndoable,
            undoPayloadJSON: outcome.undoPayloadJSON,
            repeatWorkaroundWarning: repeatWarning,
            bugReport: outcome.bugReport
        )
        return try encodeCodable(finalOutcome)
    }

    // MARK: - Computer Use

    private func runComputerAction(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let bridge = try requireBridge()
        guard let action = (Self.str("action", args)).flatMap({ BrowserComputerAction(rawValue: $0.lowercased()) })
        else {
            let known = BrowserComputerAction.allCases.map(\.rawValue).joined(separator: ", ")
            throw Self.invalid("computer `action` must be one of \(known)")
        }
        let arguments = try action.validatedArguments(
            Self.jsonDecoder.decode([String: JSONValue].self, from: Data(Self.json(args).utf8)))
        guard arguments["app"] != nil || arguments["bundleId"] != nil else {
            let payload = try await bridge.computerAction(action: action.rawValue, arguments: arguments)
            scopeTaintGate.markReadUntrusted()
            return payload
        }
        await withCheckedContinuation { computerUse.enter($0) }
        defer { computerUse.leave() }
        var allowed: ComputerApp?
        if action == .steps {
            return try await runComputerSteps(arguments, allowed: &allowed, bridge: bridge, context: context)
        }
        return try await useComputer(action, arguments, allowed: &allowed, bridge: bridge, context: context)
    }
    private func useComputer(
        _ action: BrowserComputerAction, _ arguments: [String: JSONValue], of call: [String: JSONValue]? = nil,
        allowed: inout ComputerApp?, bridge: any OhmBrowserBridge, context: AgentPolicyContext
    ) async throws -> String {
        try computerUse.propose(ComputerTarget(arguments))
        let mutates = action.isMutating(arguments)
        if mutates { try await enforceDrivingSession(for: Self.computerControlGate, context: context) }
        var found: ComputerTarget
        var answered: ComputerTarget?
        while true {
            found = try await bridge.computerTarget(action: action, arguments: arguments) ?? ComputerTarget(arguments)
            try computerUse.propose(found)
            if found.missing != nil || allowed != found.app {
                try await askAbout(found, for: call, bridge: bridge, context: context)
                allowed = found.app
                continue
            }
            if !mutates || answered == found { break }
            try await authorizeComputer(action, arguments, on: found, of: call, context: context)
            answered = found
        }
        computerUse.approve()
        if found.missing == nil { computerUse.permit() }
        await bridge.showComputerUse(
            ComputerUse(app: found.app, chatID: computerUse.chatID) { [weak self] in
                await self?.stopComputerUse()
                await self?.onComputerStopped?()
            })
        try computerUse.act()
        let payload = try await bridge.computerAction(action: action.rawValue, arguments: arguments)
        scopeTaintGate.markReadUntrusted()
        if !mutates { scopeTaintGate.markReadCredentialed() } else { invalidatePendingGrantsOnMutation() }
        return try saveComputerScreenshot(payload)
    }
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
        let allowed = await waitingForPerson({ await handler(request) })
        try Task.checkCancellation()
        guard allowed else { throw computerUse.decline(question) }
        if let missing = target.missing, !(await bridge.grantComputerPermission(missing)) {
            throw AgentDispatchError.computerUseBlocked(
                "The user approved using \(target.app.name), but \(missing.missingGuidance)")
        }
    }
    private func authorizeComputer(
        _ action: BrowserComputerAction, _ arguments: [String: JSONValue], on target: ComputerTarget,
        of call: [String: JSONValue]?, context: AgentPolicyContext
    ) async throws {
        let app = target.app.name
        let texts = BrowserComputerAction.texts(typedBy: arguments) + (call.map(BrowserComputerAction.texts) ?? [])
        let enters = arguments["do"]?.stringValue.flatMap(BrowserComputerActKind.init)?.entersText == true
        let carried = enters ? signedInTextCarried(by: texts, to: nil, target: target.app.bundleID) : nil
        let runsCommands = target.protection == .alwaysAsk || arguments["front"]?.boolValue == true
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
                let result = OhmJSON.parseObject(payload) ?? ["reply": payload]
                results.append(result)
                if result["ok"] as? Bool == false || result["effect"] as? String == ComputerEffect.refused.rawValue
                    || result["handoff"] as? Bool == true
                {
                    var reply: [String: Any] = ["ok": result["handoff"] as? Bool == true, "results": results]
                    if result["handoff"] as? Bool != true {
                        reply["failed"] =
                            "Step \(index + 1) of \(steps.count), \(step.action.rawValue): \(result["note"] as? String ?? "refused"). Remaining steps did not run."
                    }
                    if let path = result["path"] as? String, let mime = result["mimeType"] as? String {
                        reply["path"] = path
                        reply["mimeType"] = mime
                    }
                    return Self.json(reply)
                }
            } catch AgentDispatchError.sessionStopped {
                throw AgentDispatchError.sessionStopped
            } catch {
                return Self.json([
                    "ok": false, "results": results,
                    "failed":
                        "Step \(index + 1) of \(steps.count), \(step.action.rawValue): \(error.localizedDescription) Remaining steps did not run.",
                ])
            }
        }
        var reply: [String: Any] = ["ok": true, "results": results]
        if let lastPic = results.reversed().compactMap({ $0 as? [String: Any] }).first(where: { $0["path"] is String })
        {
            reply["path"] = lastPic["path"]
            reply["mimeType"] = lastPic["mimeType"]
        }
        return Self.json(reply)
    }
    private func saveComputerScreenshot(_ payload: String) throws -> String {
        guard var result = OhmJSON.parseObject(payload),
            let image = OhmJSON.extractScreenshotImage(from: &result),
            let data = Data(base64Encoded: image.base64)
        else { return payload }
        let url = try ArtifactJail(rootDirectory: artifactsDirectory).resolveURL(
            for: "computer/\(UUID().uuidString).\(image.fileExtension)", createRootIfNeeded: true)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        result["path"] = url.path
        result["byteCount"] = data.count
        result["mimeType"] = image.mimeType
        return Self.json(result)
    }

    // MARK: - Script-Owned Tabs & Resources

    public func closeHiddenCopies() async {
        copyGeneration += 1
        await closeOwnedTabs(hiddenCopyIDs, allowHumanDriving: true)
    }
    func waitForTabReady(_ id: UUID, timeoutMs: Int = 10_000) async {
        await bridge?.waitForNavigationSettle(tabID: id, timeoutMs: timeoutMs)
    }
    func closeOwnedTabs(_ ids: Set<UUID>, allowHumanDriving: Bool = false) async {
        guard let bridge, !ids.isEmpty, allowHumanDriving || !drivingSession.humanDriving else { return }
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
        latestInteractiveOnlyByTabID.removeValue(forKey: tabID)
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
            if peerTabs[tabID] != nil {
                let read = await dispatch(
                    AgentToolCall(name: "browser_read", argumentsJSON: Self.json(["tabID": tabID.uuidString])),
                    context: context)
                guard !read.isError else { throw Self.blocked(read.contentJSON) }
                return AgentResourceContent(uri: uri, mimeType: json, text: read.contentJSON)
            }
            let bridge = try requireBridge()
            let authorized = try await resolveAndAuthorizeTabID(from: ["tabID": tabID.uuidString], bridge: bridge)
            let page = try await bridge.readPage(tabID: authorized)
            try await refuseTakenOut(authorized)
            await recordPageRead(page, in: authorized)
            let text = (["# \(page.title)", page.url] + page.paragraphs).joined(separator: "\n\n")
            return AgentResourceContent(uri: uri, mimeType: "text/markdown", text: text)
        }
        throw Self.invalid("Unknown resource: \(uri)")
    }
    public static func tabID(inResourceURI uri: String) -> UUID? {
        let parts = uri.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 5, parts[0] == "ohm:", parts[2] == "tab", parts[4] == "text" else { return nil }
        return UUID(uuidString: String(parts[3]))
    }

    private static let peerMacBrowserTools: Set<String> = [
        "browser_tabs", "browser_open", "browser_navigate", "browser_snapshot",
        "browser_act", "browser_read", "browser_screenshot",
    ]
    private static let deviceReadOnlyActions: Set<String> = ["list", "snapshot", "screenshot", "logs"]
    private static let threadReadOnlyActions: Set<String> = ["list", "read"]
    private static let watchReadOnlyActions: Set<String> = ["list", "pr_list", "pr_watch", "pr_unwatch"]
    private static let memoryReadOnlyActions: Set<String> = ["recall", "search", "read"]

    /// Runs a browser tool on the paired Mac named `mac`. A tab named there joins the attached ones, so the same checks
    /// hold for it and later calls need only its ID.
    private func runOnNamedMac(
        _ name: String, tool: String, args: [String: Any], callID: String, context: AgentPolicyContext
    ) async throws -> AgentToolResult {
        guard !context.isPrivateSpace else { throw AgentDispatchError.privateSpaceReadBlocked }
        guard remote == nil else { throw Self.blocked("Another device can't forward a call to a third Mac.") }
        let bridge = try requireBridge()
        let mac = try await pairedMac(named: name, on: bridge)
        var arguments = args
        arguments["mac"] = nil
        guard tool == "browser_tabs" || tool == "browser_open" else {
            let own = await Set(bridge.listTabs(includePrivate: false).map(\.id))
            guard peerTabs.join(arguments, on: mac, except: own),
                let route = try peerTabs.route(tool, arguments, outlinedID: outlinedTabID)
            else {
                throw Self.invalid("Pass the tabID of a tab on \(mac.name), from browser_tabs(mac: \"\(mac.name)\").")
            }
            return try await runOnPeer(route, as: tool, callID: callID, context: context)
        }
        let addresses = (arguments["urls"] as? [String] ?? []) + [Self.str("url", arguments)].compactMap(\.self)
        for url in addresses.compactMap(Self.address) {
            try await authorizeOutboundURL(url, toolName: tool, context: context)
        }
        try await checkStillAllowed(tool, context: context)
        let reply = try await bridge.runOnPeer(tool, argumentsJSON: Self.json(arguments), macID: mac.id)
        guard !context.isPrivateSpace else { throw AgentDispatchError.privateSpaceReadBlocked }
        if tool == "browser_open", !reply.isError {
            let answer = (try? JSONSerialization.jsonObject(with: Data(reply.contentJSON.utf8))) ?? [String: Any]()
            for (page, tab) in peerTabs.takeOpened(answer, on: mac) {
                if page["generation"] != nil { outlinedTabID = tab.id }
                recordPeerRead(page, of: tab)
            }
            invalidatePendingGrantsOnMutation()
        }
        return AgentToolResult(
            callID: callID, toolName: tool, isError: reply.isError,
            contentJSON: reply.contentJSON.hasPrefix("{")
                ? Self.naming(mac.name, as: "mac", in: reply.contentJSON) : reply.contentJSON)
    }

    private func pairedMac(named name: String, on bridge: any OhmBrowserBridge) async throws -> AgentPeerMac {
        let (macs, wanted) = (await bridge.peerMacs(), name.lowercased())
        let exact = macs.filter { [$0.id.uuidString.lowercased(), $0.name.lowercased()].contains(wanted) }
        let matches = exact.isEmpty ? macs.filter { $0.name.lowercased().contains(wanted) } : exact
        guard matches.count == 1 else {
            let known = macs.map(\.name).sorted().joined(separator: ", ")
            throw Self.blocked(
                "\(matches.isEmpty ? "No paired Mac is" : "More than one paired Mac is") named “\(name)”."
                    + (known.isEmpty ? "" : " Paired: \(known)."))
        }
        return matches[0]
    }

    // MARK: - Tabs on Other Macs

    /// Runs a call about an attached tab on the Mac it is open on, which holds it to its own rules as well. Nothing here
    /// stands in for a tab that can't be reached.
    private func runOnPeer(
        _ route: AgentPeerTabs.Route, as name: String, callID: String, context: AgentPolicyContext
    ) async throws -> AgentToolResult {
        let bridge = try requireBridge()
        let tab = route.tab
        try await checkPeerRoute(route, bridge: bridge, context: context)
        if !tab.isLive {
            try await checkStillAllowed(name, context: context)
            return serveSnapshotPeerTab(route, as: name, callID: callID)
        }
        try await authorizeSending(to: route, context: context)
        try await checkStillAllowed(name, context: context)
        let reply: AgentPeerReply
        do {
            reply = try await bridge.runOnPeer(
                route.tool, argumentsJSON: Self.json(route.arguments), macID: tab.macID)
        } catch let error where !(error is CancellationError) {
            throw Self.blocked("\(error.localizedDescription) \(tab.note)")
        }
        try await checkPeerRoute(route, bridge: bridge, context: context)
        let answer = (try? JSONSerialization.jsonObject(with: Data(reply.contentJSON.utf8))) ?? [String: Any]()
        let page = answer as? [String: Any]
        guard !reply.isError else {
            let failed = (page ?? [:]).merging(["mac": tab.macName, "note": tab.note]) { $1 }
            return AgentToolResult(callID: callID, toolName: name, isError: true, contentJSON: Self.json(failed))
        }
        let known = Set(peerTabs.tabs.map(\.id))
        peerTabs.take(answer, from: route)
        if page?["generation"] != nil {
            let opened = peerTabs.tabs.last { !known.contains($0.id) }
            outlinedTabID = route.tool == "browser_open" ? opened?.id ?? outlinedTabID : tab.id
        }
        recordPeerRead(answer, of: peerTabs[tab.id] ?? tab)
        // The other Mac keeps no picture for this one, so one to show is kept here.
        var content = reply.contentJSON
        if route.tool == "browser_screenshot", Self.flag("show", route.arguments), var shown = page,
            let data = ((shown["base64PNG"] ?? shown["base64JPEG"]) as? String).flatMap({ Data(base64Encoded: $0) })
        {
            try await show(BrowserPagePicture(data: data, title: tab.title, address: tab.address), in: &shown)
            content = Self.json(shown)
        }
        if !Self.isReadOnlyCall(route.tool, args: route.arguments) { invalidatePendingGrantsOnMutation() }
        return AgentToolResult(
            callID: callID, toolName: name, isError: false,
            contentJSON: page == nil ? content : Self.naming(tab.macName, as: "mac", in: content),
            source: page?["tab"] as? String)
    }
    /// Answers a read or transcript call for a snapshot-only peer tab (iPhone/iPad) directly from the captured excerpt.
    private func serveSnapshotPeerTab(
        _ route: AgentPeerTabs.Route, as name: String, callID: String
    ) -> AgentToolResult {
        if let rawIDs = route.arguments["tabIDs"] as? [String], rawIDs.count > 1 {
            let matched = rawIDs.compactMap { UUID(uuidString: $0).flatMap { peerTabs[$0] } }
            var pages: [[String: Any]] = []
            for item in matched {
                var page: [String: Any] = [
                    "tabID": item.id.uuidString, "title": item.title, "url": item.address,
                    "device": item.macName, "capturedOnSend": true,
                ]
                if let excerpt = item.excerpt, !excerpt.isEmpty {
                    page["text"] = excerpt
                    recordPeerRead(page, of: item)
                } else {
                    page["note"] =
                        "No live excerpt was captured when sent. Use browser_fetch or browser_copy with its url if it is a public page."
                }
                pages.append(page)
            }
            return AgentToolResult(
                callID: callID, toolName: name, isError: false,
                contentJSON: Self.json(["device": route.tab.macName, "capturedOnSend": true, "pages": pages]))
        }
        let tab = route.tab
        let source = "“\(tab.title)” \(tab.address) [tabID: \(tab.id.uuidString)]"
        guard let excerpt = tab.excerpt, !excerpt.isEmpty else {
            let payload: [String: Any] = [
                "tab": source, "title": tab.title, "url": tab.address, "device": tab.macName,
                "openOnThisMac": false,
                "note":
                    "This tab is open on \(tab.macName), not on this Mac, and no live excerpt was captured when the message was sent. Pass its url to browser_fetch or browser_copy if it is a public page.",
            ]
            return AgentToolResult(
                callID: callID, toolName: name, isError: true, contentJSON: Self.json(payload), source: source)
        }
        let payload: [String: Any] = [
            "tab": source, "title": tab.title, "url": tab.address, "device": tab.macName,
            "capturedOnSend": true, "text": excerpt,
        ]
        recordPeerRead(payload, of: tab)
        return AgentToolResult(
            callID: callID, toolName: name, isError: false, contentJSON: Self.json(payload), source: source)
    }

    private func checkPeerRoute(
        _ route: AgentPeerTabs.Route, bridge: any OhmBrowserBridge, context: AgentPolicyContext
    ) async throws {
        let isTakenOut = await !bridge.takenOutTabs().isDisjoint(with: route.tabIDs)
        let isServed =
            route.tab.isLive
            ? AgentPeerTabs.servedTools.contains(route.tool)
            : AgentPeerTabs.snapshotTools.contains(route.tool)
        guard
            AgentPeerTabGate().routes(
                attached: route.tabIDs.allSatisfy { peerTabs[$0] != nil },
                served: isServed,
                privateChat: context.isPrivateSpace, takenOut: isTakenOut)
        else {
            throw context.isPrivateSpace
                ? AgentDispatchError.privateSpaceReadBlocked
                : isTakenOut ? AgentDispatchError.tabTakenOut : AgentDispatchError.tabClosed(address: nil)
        }
    }

    /// Asks before what another signed-in page says goes to the tab's site, which only this Mac knows was read.
    private func authorizeSending(to route: AgentPeerTabs.Route, context: AgentPolicyContext) async throws {
        let addresses =
            (route.arguments["urls"] as? [String] ?? []) + [Self.str("url", route.arguments)].compactMap(\.self)
        for url in addresses.compactMap(Self.address) {
            try await authorizeOutboundURL(url, toolName: route.tool, context: context)
        }
        guard let text = Self.str("text", route.arguments) else { return }
        let origin = Self.strictCanonicalOrigin(forURLString: route.tab.address)
        let site = URL(string: route.tab.address)?.host ?? route.tab.title
        guard let carried = signedInTextCarried(by: [text], to: origin, target: origin ?? site) else { return }
        try await authorizeSending(
            AgentApprovalRequest(
                toolName: route.tool, domain: site, actionSummary: "Enter text on \(site)",
                reversibility: .irreversible, detail: text, targetOrigin: origin, kind: .submit,
                signedInTextSource: carried.site, reason: carried.reason(to: site)),
            target: origin ?? site, context: context)
    }

    /// Keeps what `answer` says of `tab` as read from a signed-in page: the person attached it for its sign-in, and only
    /// its own Mac could look for a sign of one.
    private func recordPeerRead(_ answer: Any, of tab: AgentPeerTab) {
        if let pages = (answer as? [String: Any])?["pages"] as? [[String: Any]] {
            for page in pages {
                guard let id = (page["tabID"] as? String).flatMap(UUID.init(uuidString:)), let read = peerTabs[id]
                else { continue }
                recordPeerRead(page, of: read)
            }
            return
        }
        recordReadOrigin(Self.strictCanonicalOrigin(forURLString: tab.address))
        var (texts, links): ([String], [String]) = ([], [])
        func collect(_ value: Any, key: String) {
            switch value {
            case let text as String where key == "url" || key == "href": links.append(text)
            case let text as String where !key.hasPrefix("base64"): texts.append(text)
            case let items as [Any]: for item in items { collect(item, key: key) }
            case let object as [String: Any]: for (key, item) in object { collect(item, key: key) }
            default: break
            }
        }
        collect(answer, key: "")
        recordText(texts.joined(separator: "\n"), url: tab.address, isSignedIn: true, links: links)
    }

    // MARK: - Policy Gates

    private static let pageReadTools: Set<String> = [
        "browser_search", "browser_fetch", "browser_snapshot", "browser_read", "browser_transcript", "browser_media",
        "browser_copy", "browser_evaluate", "browser_screenshot", "browser_console", "browser_network",
        "browser_inspect",
    ]
    private static let mutatingTools: Set<String> = [
        "browser_act", "browser_batch", "browser_menu", "browser_open", "browser_copy", "browser_show",
        "browser_close", "browser_focus", "browser_navigate", scriptEvaluationGate, computerControlGate,
    ]
    private static let readOnlyTools: Set<String> = [
        "browser_tabs", "browser_search", "browser_fetch", "browser_snapshot", "browser_read", "browser_transcript",
        "browser_media", "browser_screenshot", "browser_spaces", "browser_adblock", "browser_menu", "browser_repl",
        "browser_console", "browser_network", "browser_inspect",
        "activity", "workspace_locate", "workspace_list", "workspace_read",
        "orchestrator_capabilities", "delegate_task", "task_status", "ask_question", "visuals_guide",
        "ohm_diagnose", AgentToolCatalog.toolSearchToolName,
    ]
    private static func isReadOnlyCall(_ toolName: String, args: [String: Any]) -> Bool {
        if readOnlyTools.contains(toolName) { return true }
        let action = trimmed(str("action", args)).lowercased()
        switch toolName {
        case "device": return deviceReadOnlyActions.contains(action)
        case "thread": return threadReadOnlyActions.contains(action)
        case "watch": return watchReadOnlyActions.contains(action)
        case "memory": return action.isEmpty || memoryReadOnlyActions.contains(action)
        default: return false
        }
    }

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
        } else {
            scopedTabs = nonPrivateTabs.first(where: \.isActive).map { [$0] } ?? []
        }
        scopeTaintGate.configure(
            attachedTabs: context.isPrivateSpace ? 0 : scopedTabs.count, isPrivate: context.isPrivateSpace)
        if inScopeOrigins.isEmpty && !context.isPrivateSpace {
            inScopeOrigins.formUnion(scopedTabs.compactMap { URL(string: $0.urlString).flatMap(Self.canonicalOrigin) })
        }
    }
    private func enforcePrivateSpaceReadGate(for toolName: String, context: AgentPolicyContext) throws {
        guard context.isPrivateSpace else { return }
        if (Self.pageReadTools.contains(toolName) && scopeTaintGate.readGrants == 0)
            || AgentToolCatalog.workspaceToolNames.contains(toolName)
        {
            throw AgentDispatchError.privateSpaceReadBlocked
        }
    }
    private func enforceComputerUseGate(for toolName: String, context: AgentPolicyContext) throws {
        guard toolName == "computer" else { return }
        try requireNonPrivate(context)
        guard context.computerUseEnabled else {
            throw AgentDispatchError.computerUseBlocked(
                "Computer use is off. Enable it in Ohm Settings > Advanced > Command Line > Computer use.")
        }
    }
    private func enforceDrivingSession(for toolName: String, context: AgentPolicyContext) async throws {
        guard Self.mutatingTools.contains(toolName) else { return }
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
            throw drivingSession.humanDriving ? AgentDispatchError.humanDriving : AgentDispatchError.sessionStopped
        }
    }
    private static func isAllowedInLookMode(toolName: String, args: [String: Any] = [:]) -> Bool {
        if toolName == AgentToolCatalog.toolCallToolName {
            guard let innerName = optionalTrimmed(Self.str("name", args)), !innerName.isEmpty,
                innerName != AgentToolCatalog.toolCallToolName
            else { return false }
            let innerArgs = (args["arguments"] as? [String: Any]) ?? [:]
            return isAllowedInLookMode(toolName: innerName, args: innerArgs)
        }
        guard isReadOnlyCall(toolName, args: args) else { return false }
        if toolName == "delegate_task" {
            let worktree = AgentDelegationIsolation.worktree.rawValue
            if trimmed(Self.str("isolation", args)).lowercased() == worktree { return false }
            if let items = args["tasks"] as? [[String: Any]],
                items.contains(where: { trimmed(Self.str("isolation", $0)).lowercased() == worktree })
            {
                return false
            }
        }
        return true
    }

    private func executeDelegateTask(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let host = try requireOrchestrationHost(context: context)
        let callerDial = await context.currentPermissions().mode
        let sharedContext = Self.trimmed(Self.str("context", args))
        let defaultTarget = (args["target"] as? [String: Any]).map(Self.orchestrationTarget)
        let defaultIsolation =
            (Self.str("isolation", args)).flatMap(AgentDelegationIsolation.init(rawValue:)) ?? .shared
        let defaultMode = Self.str("mode", args).flatMap(AgentDelegationMode.init(rawValue:)) ?? .async
        let timeoutMs = Self.int("timeoutMs", args)
        func combined(_ task: String) -> String {
            sharedContext.isEmpty ? task : "\(sharedContext)\n\nTask:\n\(task)"
        }
        if let rawTasks = args["tasks"] as? [[String: Any]] {
            guard !rawTasks.isEmpty else { throw Self.invalid("delegate_task 'tasks' must not be empty.") }
            guard rawTasks.count <= AgentDelegationLimits.maxActiveSubagents else {
                throw AgentDelegationError.tooManyActive(max: AgentDelegationLimits.maxActiveSubagents)
            }
            let requests = try rawTasks.map { item -> AgentDelegateTaskRequest in
                let text = try Self.req("task", item)
                return AgentDelegateTaskRequest(
                    task: combined(text),
                    target: (item["target"] as? [String: Any]).map(Self.orchestrationTarget) ?? defaultTarget,
                    title: Self.str("title", item), role: Self.str("role", item) ?? Self.str("role", args),
                    isolation: (Self.str("isolation", item)).flatMap(AgentDelegationIsolation.init(rawValue:))
                        ?? defaultIsolation,
                    mode: defaultMode, timeoutMs: timeoutMs, callerTrustDial: callerDial)
            }
            var results: [Result<AgentDelegatedTaskStatus, any Error>?] = Array(repeating: nil, count: requests.count)
            await withTaskGroup(of: (Int, Result<AgentDelegatedTaskStatus, any Error>).self) { group in
                for (index, req) in requests.enumerated() {
                    group.addTask {
                        do { return (index, .success(try await host.delegateTask(req))) } catch {
                            return (index, .failure(error))
                        }
                    }
                }
                for await (index, result) in group { results[index] = result }
            }
            let outcomes = results.compactMap { result -> String? in
                guard let result else { return nil }
                switch result {
                case .success(let status):
                    return (try? encodeCodable(status)) ?? Self.json(["status": status.status])
                case .failure(let error):
                    let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
                    return Self.json(["status": "failed", "error": message])
                }
            }
            return "{\"tasks\":[\(outcomes.joined(separator: ","))]}"
        }
        let req = AgentDelegateTaskRequest(
            task: combined(try Self.req("task", args)),
            target: defaultTarget,
            title: Self.str("title", args), role: Self.str("role", args),
            isolation: defaultIsolation, mode: defaultMode, timeoutMs: timeoutMs,
            callerTrustDial: callerDial)
        return try encodeCodable(try await host.delegateTask(req))
    }
    private func enforceTrustDial(toolName: String, mode: TrustDialMode, args: [String: Any] = [:]) throws {
        guard mode == .look, !Self.isAllowedInLookMode(toolName: toolName, args: args) else { return }
        throw AgentDispatchError.deniedByTrustDial(mode: mode, tool: toolName)
    }
    private func requireHighImpactGrant(
        _ request: AgentApprovalRequest, tabID: UUID?, ref: String?, context: AgentPolicyContext
    ) async throws {
        dispatchGrantGate.issueGrant(bindingValid: isBindingValid(tabID: tabID, ref: ref))
        let isAnswered: Bool
        do { isAnswered = try await authorize(request, asksAlways: true, context: context) } catch {
            dispatchGrantGate.expire()
            throw error
        }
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
    private func redirectOrigins(context: AgentPolicyContext) async -> Set<String>? {
        guard scopeTaintGate.readCredentialed, !(await context.currentPermissions().hasFullAccess) else { return nil }
        return inScopeOrigins.union(approvedOrigins)
    }
    func authorizeOutboundSearch(_ queries: [String], context: AgentPolicyContext) async throws {
        guard let carried = signedInTextCarried(by: queries, to: nil, target: "search") else { return }
        let query = queries.joined(separator: " · ")
        try await authorizeSending(
            AgentApprovalRequest(
                toolName: "browser_search", domain: String(localized: "Web search"),
                actionSummary: "Search the web for “\(query.prefix(160))”", reversibility: .irreversible, detail: query,
                targetOrigin: "search", kind: .navigate, signedInTextSource: carried.site,
                reason: carried.reason(to: "a search engine")),
            target: "search", context: context)
    }
    private func authorizeOutboundURL(_ url: URL, toolName: String, context: AgentPolicyContext) async throws {
        let targetOrigin = Self.canonicalOrigin(for: url) ?? url.absoluteString.lowercased()
        guard let carried = signedInTextCarried(by: [url.absoluteString], to: targetOrigin, target: targetOrigin)
        else { return }
        let host = url.host ?? targetOrigin
        try await authorizeSending(
            AgentApprovalRequest(
                toolName: toolName, domain: url.absoluteString, actionSummary: "Open \(host)",
                reversibility: .irreversible, detail: url.absoluteString, targetOrigin: targetOrigin, kind: .navigate,
                signedInTextSource: carried.site, reason: carried.reason(to: host)),
            target: targetOrigin, context: context)
    }

    /// Asks for a request that leaves the turn's scope, and holds it to `ScopeTaintGate`. An approval covers this
    /// origin, and the signed-in site whose text it sends, until the turn ends.
    private func authorizeSending(_ request: AgentApprovalRequest, target: String, context: AgentPolicyContext)
        async throws
    {
        let approved = try await authorize(
            request, asksAlways: request.signedInTextSource != nil, context: context)
        let permissions = await context.currentPermissions()
        scopeTaintGate.requestOutOfScopeEgress(
            approved: approved, hasFullAccess: permissions.hasFullAccess, asksNothing: permissions.hasFullAccess,
            carriesSignedInText: request.signedInTextSource != nil)
        guard scopeTaintGate.egressAllowed else { throw AgentDispatchError.declinedByPerson(request) }
        guard approved else { return }
        approvedOrigins.insert(target)
        if let source = request.signedInTextSource {
            approvedTextRoutes.insert(TextRoute(source: source, target: target))
        }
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
        guard let raw = optionalTrimmed(raw) else { return nil }
        if raw.hasPrefix("/") || raw.hasPrefix("~") {
            let file = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath)
            return FileManager.default.fileExists(atPath: file.path) ? file : nil
        }
        guard let url = URL(string: raw) else { return nil }
        switch url.scheme?.lowercased() {
        case "http", "https", "file": return url
        case "about": return raw == "about:blank" ? url : nil
        case nil: return raw.contains(".") ? URL(string: "https://" + raw) : nil
        default:
            return url.host == nil && Int(url.path.isEmpty ? "" : String(url.path.prefix { $0 != "/" })) != nil
                ? URL(string: "http://" + raw) : nil
        }
    }
    private func authorizeOpening(_ url: URL, toolName: String, context: AgentPolicyContext) async throws {
        if url.isFileURL {
            guard remote == nil else { throw Self.blocked("Another device can't open files on this Mac.") }
            try await authorize(
                AgentApprovalRequest(
                    toolName: toolName, domain: "", actionSummary: "Open \(url.lastPathComponent) from this Mac",
                    reversibility: .ohmCanUndo, detail: url.path, kind: .submit),
                asksAlways: true, context: context)
            scopeTaintGate.markReadCredentialed()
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
    private func checkStillAllowed(_ toolName: String, context: AgentPolicyContext) async throws {
        try enforceTrustDial(toolName: toolName, mode: await context.currentPermissions().mode)
        try Task.checkCancellation()
        if drivingSession.humanDriving { throw AgentDispatchError.humanDriving }
    }
    private static func addresses(in words: String) -> [URL] {
        guard let links = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        return links.matches(in: words, range: NSRange(words.startIndex..., in: words)).compactMap(\.url).filter {
            ["http", "https"].contains($0.scheme?.lowercased())
        }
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
        let pays = (await paymentCheck(tabID: tabID, tabURL: tabURL, bridge: bridge))?.pays(running: expression) == true
        var carried = signedInTextCarried(by: [expression], to: origin, target: origin ?? site)
        var reason = carried?.reason(to: site)
        if carried == nil, scopeTaintGate.readCredentialed, Self.sendsFromScript(expression, on: host) {
            (carried, reason) = (
                CarriedText(site: site, excerpt: ""), "The script can send what it reads on \(site) to another site."
            )
        }
        guard pays || carried != nil || !Self.isLocalDevelopmentURL(url) else { return }
        try await authorize(
            AgentApprovalRequest(
                toolName: "browser_evaluate", domain: host, actionSummary: "Run custom JavaScript on \(site)",
                reversibility: .siteCanUndo, tabID: tabID, detail: expression, targetOrigin: origin,
                kind: pays ? .pay : .submit, signedInTextSource: carried?.site, reason: reason),
            asksAlways: true, context: context)
    }
    private static let scriptAddressRegex = try? NSRegularExpression(
        pattern: #"(?:https?:|wss?:|["'`])//([a-z0-9.\-]+)"#)
    /// What a script sends with: a request, a message, a form, a new page, or an address it writes. Reading `href`,
    /// `src`, `action` or `location` sends nothing, nor does a selector that names one.
    private static let scriptSinkRegex = try? NSRegularExpression(
        pattern: [
            #"\b(?:fetch|xmlhttprequest|sendbeacon|websocket|eventsource|postmessage)\b|rtcpeer"#,
            #"\b(?:import|open|submit|requestsubmit)\s*\("#,
            #"(?<![-\w\[])location\s*(?:\.\s*(?:assign|replace)\s*\(|=(?!=))"#,
            #"(?:\.\s*|\[\s*["'`])(?:src|srcset|href|action|location)(?:["'`]\s*\])?\s*\+?=(?!=)"#,
            #"\bsetattribute\s*\(\s*["'`](?:src|srcset|href|action)\b"#,
            #"\b(?:innerhtml|outerhtml)\s*\+?=(?!=)|\b(?:insertadjacenthtml|document\s*\.\s*write(?:ln)?)\s*\("#,
        ].joined(separator: "|"))

    /// Whether `expression`, run on `host`, can take what it reads there to another site.
    static func sendsFromScript(_ expression: String, on host: String) -> Bool {
        let lower = expression.lowercased()
        let whole = NSRange(lower.startIndex..., in: lower)
        guard let sink = scriptSinkRegex, let address = scriptAddressRegex else { return true }
        // A script put together as it runs can hide what it sends with.
        let isHidden = lower.range(of: #"\b(?:eval|new\s+function)\s*\("#, options: .regularExpression) != nil
        guard isHidden || sink.firstMatch(in: lower, range: whole) != nil else { return false }
        if isHidden || ["atob(", "fromcharcode"].contains(where: { lower.contains($0) }) { return true }
        let site = PublicSuffix.etldPlusOne(for: host)
        return address.matches(in: lower, range: whole).contains { match in
            Range(match.range(at: 1), in: lower).map { PublicSuffix.etldPlusOne(for: String(lower[$0])) != site }
                ?? true
        }
    }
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
        var action = request.proposedAction
        // Full Access is the person's yes to everything but a payment, text from their signed-in pages included.
        if permissions.hasFullAccess { action.signedInTextSource = nil }
        let decision = ActionBlastRadiusGate.evaluate(
            action: action, taint: effectiveTaint, sourceOrigin: sourceOrigin ?? "",
            permissions: permissions)
        let gateReason: String?
        switch decision.disposition {
        case .blockTainted(let reason): throw Self.blocked(reason)
        case .allowSilently where !asksAlways || permissions.hasFullAccess: return false
        case .stageForDryRunCommit where !asksAlways: return false
        case .requireExplicitApproval(let reason):
            gateReason = request.kind == .pay ? reason : nil
        case .allowSilently, .stageForDryRunCommit: gateReason = nil
        }
        let enriched = request.withScopeContext(
            taint: effectiveTaint, sourceOrigin: sourceOrigin, reason: request.reason ?? gateReason)
        guard let handler = context.approvalHandler else { throw AgentDispatchError.approvalRequired(enriched) }
        if !(await waitingForPerson { await handler(enriched) }) { throw AgentDispatchError.declinedByPerson(enriched) }
        return true
    }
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

    // MARK: - Login

    private func executeLogin(
        tabID: UUID, args: [String: Any], bridge: any OhmBrowserBridge, context: AgentPolicyContext
    ) async throws -> String {
        guard let rawID = Self.optionalNonEmpty(Self.str("id", args)) else {
            guard case .listed(let options, let hasMatchingPasskey) = try await bridge.loginList(tabID: tabID) else {
                return Self.json(["tabID": tabID.uuidString, "options": [], "hasMatchingPasskey": false])
            }
            var answer: [String: Any] = [
                "tabID": tabID.uuidString,
                "options": options.map { option -> [String: Any] in
                    var entry: [String: Any] = [
                        "id": option.id.uuidString, "site": option.site, "account": option.account,
                        "fields": option.fields,
                    ]
                    if let provider = option.provider { entry["provider"] = provider }
                    return entry
                },
                "hasMatchingPasskey": hasMatchingPasskey,
            ]
            if options.isEmpty { answer["note"] = "No saved login or passkey fits this page or its frames." }
            return Self.json(answer)
        }
        guard let id = UUID(uuidString: rawID) else { throw Self.invalid("Invalid login `id`") }
        var allowed = false
        while true {
            let reply = try await bridge.loginFill(tabID: tabID, id: id, allowed: allowed)
            invalidatePendingGrantsOnMutation()
            switch reply {
            case .listed:
                return Self.json(["ok": false, "tabID": tabID.uuidString])
            case .asksFirst(_, let site, let summary):
                try await authorize(
                    AgentApprovalRequest(
                        toolName: "browser_login", domain: site, actionSummary: summary,
                        reversibility: .siteCanUndo, tabID: tabID, targetOrigin: "https://\(site)", kind: .fill),
                    asksAlways: true, context: context)
                allowed = true
            case .filled(let filled, let missed, let sent, let urlChanged, let url, let note, let rejected):
                markCredentialed(origin: Self.strictCanonicalOrigin(forURLString: url))
                var answer: [String: Any] = [
                    "tabID": tabID.uuidString, "filled": filled, "missed": missed, "sent": sent,
                    "urlChanged": urlChanged, "url": url, "note": note,
                ]
                if rejected { answer["rejected"] = true }
                return Self.json(answer)
            case .passkeyArmed(let note):
                let url = await resolveTabURLString(tabID: tabID, bridge: bridge)
                markCredentialed(origin: Self.strictCanonicalOrigin(forURLString: url))
                return Self.json(["tabID": tabID.uuidString, "armed": true, "url": url, "note": note])
            }
        }
    }

    // MARK: - Snapshots & Actions Helpers

    public func prefetchPageContext(
        tabID: UUID, maxChars: Int = 4000, context: AgentPolicyContext = AgentPolicyContext(),
        timeout: Duration = .milliseconds(1200)
    ) async -> PrefetchedPageExcerpt? {
        guard !context.isPrivateSpace, !scopeTaintGate.isPrivateSpace, !Task.isCancelled, let bridge else { return nil }
        let tabs = await visibleTabs(on: bridge)
        guard let tab = tabs.first(where: { $0.id == tabID }),
            attachedTabIDs.isEmpty || attachedTabIDs.contains(tabID),
            let scheme = URL(string: tab.urlString)?.scheme?.lowercased(), scheme == "http" || scheme == "https",
            let page = (try? await timeout.wait { try await bridge.readPage(tabID: tabID) }) ?? nil, !Task.isCancelled
        else { return nil }
        if !page.url.isEmpty,
            let pageScheme = URL(string: page.url)?.scheme?.lowercased(), pageScheme != "http" && pageScheme != "https"
        {
            return nil
        }
        guard let excerpt = Self.compactPageExcerpt(page.paragraphs, maxChars: maxChars),
            await !showsSignIn(page, in: tabID)
        else { return nil }
        await recordPageRead(page, in: tabID)
        return PrefetchedPageExcerpt(
            title: page.title.isEmpty ? tab.title : page.title,
            url: page.url.isEmpty ? tab.urlString : page.url, excerpt: excerpt)
    }
    private func captureAndRecordSnapshot(
        tabID: UUID, interactiveOnly: Bool = true, showHidden: Bool = false,
        selector: String? = nil, rootRef: String? = nil, bridge: any OhmBrowserBridge, context: AgentPolicyContext
    ) async throws -> AgentSnapshotResult {
        let snap = try await bridge.snapshot(
            tabID: tabID, interactiveOnly: interactiveOnly, showHidden: showHidden,
            selector: selector, rootRef: rootRef)
        await recordSnapshot(snap, tabID: tabID, rootRef: rootRef, context: context)
        if rootRef == nil { latestInteractiveOnlyByTabID[tabID] = interactiveOnly }
        outlinedTabID = tabID
        return snap
    }
    private func outlineAfterAction(
        tabID: UUID, bridge: any OhmBrowserBridge, context: AgentPolicyContext
    ) async -> AgentSnapshotResult? {
        try? await captureAndRecordSnapshot(
            tabID: tabID, interactiveOnly: latestInteractiveOnlyByTabID[tabID] ?? true, bridge: bridge,
            context: context)
    }
    /// Takes up what an earlier connection of the same agent was shown, whose refs this one may name.
    private func takeUpCachedSnapshot(
        tabID: UUID, bridge: any OhmBrowserBridge, context: AgentPolicyContext
    ) async {
        guard latestGenerationByTabID[tabID] == nil, let cached = await bridge.cachedSnapshot(for: tabID) else {
            return
        }
        await recordSnapshot(cached.snapshot, tabID: tabID, rootRef: nil, context: context)
        latestInteractiveOnlyByTabID[tabID] = cached.interactiveOnly
    }
    private func recordSnapshot(
        _ snap: AgentSnapshotResult, tabID: UUID, rootRef: String?, context: AgentPolicyContext
    ) async {
        recordReadOrigin(Self.strictCanonicalOrigin(forURLString: snap.url))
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
        if !context.isPrivateSpace, !scopeTaintGate.readCredentialed,
            let origin = URL(string: snap.url).flatMap(Self.canonicalOrigin)
        {
            inScopeOrigins.insert(origin)
        }
    }
    private func openTab(
        rawURL: String?, background: Bool, returnSnapshot: Bool, returnRead: Bool = false,
        previewBudget: Int = 0, bridge: any OhmBrowserBridge, context: AgentPolicyContext
    ) async throws -> String {
        guard let url = Self.address(rawURL) else {
            throw Self.invalid("browser_open needs a web address or a file's path")
        }
        try await authorizeOpening(url, toolName: "browser_open", context: context)
        let tab =
            if !background {
                try await bridge.openTab(url: url, background: false)
            } else if remote != nil {
                try await bridge.openTabForDevice(url: url)
            } else {
                try await bridge.openBackgroundTab(url: url)
            }
        if Task.isCancelled {
            _ = await bridge.closeTab(id: tab.id)
            throw CancellationError()
        }
        attachedTabIDs.insert(tab.id)
        if !background || attachedTabID == nil { (attachedTabID, usedTab) = (tab.id, (tab.id, true)) }
        if !context.isPrivateSpace, !scopeTaintGate.readCredentialed {
            inScopeOrigins.insert(Self.canonicalOrigin(for: url) ?? url.absoluteString.lowercased())
        }
        invalidatePendingGrantsOnMutation()
        return try await describeOpened(
            tab, returnSnapshot: returnSnapshot, returnRead: returnRead, previewBudget: previewBudget,
            bridge: bridge, context: context)
    }
    private func describeOpened(
        _ tab: AgentTabSummary, returnSnapshot: Bool, returnRead: Bool, previewBudget: Int = 0,
        bridge: any OhmBrowserBridge, context: AgentPolicyContext
    ) async throws -> String {
        if Task.isCancelled { return try encodeCodable(tab) }
        guard returnSnapshot || returnRead, !context.isPrivateSpace else { return try encodeCodable(tab) }
        var dict = OhmJSON.object(tab) as? [String: Any] ?? [:]
        let totalBudget = previewBudget > 0 ? previewBudget : (returnSnapshot && returnRead ? 4_000 : 4_000)
        let snapBudget = returnRead ? totalBudget / 2 : totalBudget
        let readBudget = returnSnapshot ? totalBudget / 2 : (previewBudget > 0 ? previewBudget : 8_000)
        if returnSnapshot,
            let snap = try? await captureAndRecordSnapshot(tabID: tab.id, bridge: bridge, context: context)
        {
            if !snap.title.isEmpty { dict["title"] = snap.title }
            dict["tree"] = Self.compactSnapshotTree(snap.tree, maxChars: snapBudget)
            if let loadNote = snap.loadNote { dict["loadNote"] = loadNote }
            (dict["generation"], dict["refsCount"], dict["url"]) = (snap.generation, snap.refsCount, snap.url)
        }
        if returnRead, let read = try? await bridge.readPage(tabID: tab.id) {
            await recordPageRead(read, in: tab.id)
            if !read.title.isEmpty { dict["title"] = read.title }
            if let loadNote = read.loadNote { dict["loadNote"] = loadNote }
            var kept: [String] = []
            var used = 0
            var truncated = false
            for paragraph in read.paragraphs {
                let extra = kept.isEmpty ? paragraph.count : paragraph.count + 2
                if used + extra > readBudget {
                    if kept.isEmpty {
                        kept.append(String(paragraph.prefix(readBudget)) + "…")
                    }
                    truncated = true
                    break
                }
                kept.append(paragraph)
                used += extra
            }
            dict["paragraphs"] = kept
            if truncated { dict["readTruncated"] = true }
            if !read.links.isEmpty {
                dict["links"] = Array(read.links.prefix(10)).map { ["text": $0.text, "url": $0.url] }
            }
        }
        return Self.json(dict)
    }
    private func resolveActionText(
        rawAction: String, args: [String: Any], tabID: UUID, bridge: any OhmBrowserBridge, context: AgentPolicyContext
    ) async throws -> String? {
        let text = Self.str("text", args)
        guard rawAction.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "upload" else { return text }
        guard !context.isPrivateSpace else { throw AgentDispatchError.privateSpaceReadBlocked }
        let jail = ArtifactJail(rootDirectory: artifactsDirectory)
        var files: [URL] = []
        for raw in (args["paths"] as? [String] ?? []) + [Self.str("path", args)].compactMap({ $0 }) where !raw.isEmpty {
            let file =
                (try? jail.resolveURL(for: raw, createRootIfNeeded: false))
                .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
                ?? URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).resolvingSymlinksInPath()
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                throw Self.invalid("No file at '\(raw)'")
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
            let name = Self.optionalNonEmpty(Self.str("fileName", args)).map { ($0 as NSString).lastPathComponent }
            let bytes = (Self.str("contentBase64", args)).flatMap {
                Data(base64Encoded: $0, options: .ignoreUnknownCharacters)
            }
            guard let content = bytes ?? text.map({ Data($0.utf8) }) else {
                throw Self.invalid("upload needs `paths`, or `fileName` with `text`")
            }
            let file = try jail.resolveURL(
                for: "uploads/\(UUID().uuidString)/\(name ?? "document.txt")", createRootIfNeeded: true)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: file, options: .atomic)
            files = [file]
        }
        return Self.json(["paths": files.map(\.path)])
    }
    private static let supportedActVerbs: Set<String> = [
        "click", "doubleclick", "rightclick", "drag", "type", "press", "select", "hover", "focus", "scroll", "upload",
    ]

    private static func isStaleRefMessage(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("ref not found or expired")
            || lower.contains("disconnected from dom")
            || lower.contains("fingerprint mutated")
            || lower.contains("is stale")
            || lower.contains("was not found in generation")
    }

    /// The element a stale ref named, found again as it is now: by the query that came with the ref, or by the role and
    /// name it had. One of another origin is not the same element, and neither is one for a ref of no known origin.
    private func freshTarget(
        for prior: PageRef?, fallback: AgentElementQuery?, tabID: UUID, bridge: any OhmBrowserBridge
    ) async -> PageRef? {
        guard let prior else { return nil }
        let own =
            prior.role.isEmpty || prior.name.isEmpty
            ? nil : AgentElementQuery(role: prior.role, name: prior.name, isExactName: true)
        guard let query = fallback?.exactly ?? own,
            let fresh = try? await bridge.resolveRef(query, in: tabID), fresh.origin == prior.origin
        else { return nil }
        return fresh
    }

    /// Asks for and does one action. A ref that went stale is looked up again once, and what it finds, `resolved`, goes
    /// through every check here as a target of its own.
    private func performValidatedAction(
        toolName: String, tabID: UUID, ref: String, rawAction: String, text: String?,
        clearFirstOverride: Bool?, place: AgentActPlace = AgentActPlace(), bridge: any OhmBrowserBridge,
        context: AgentPolicyContext, resolved: PageRef? = nil, fallback: AgentElementQuery? = nil
    ) async throws -> AgentActResult {
        let trimmed = rawAction.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let action = trimmed == "fill" ? "type" : trimmed
        guard Self.supportedActVerbs.contains(action) else {
            throw Self.invalid(
                "Unsupported action '\(rawAction)'. Expected click, doubleclick, rightclick, drag, fill, type, press, select, hover, focus, scroll, upload, accept or dismiss."
            )
        }
        let keys = action == "press" ? AgentPressedKeys(text) : nil
        guard action != "press" || keys != nil else {
            throw Self.invalid(
                "press needs `text` with the keys, such as Enter or Shift+Tab. To press a button, use click.")
        }
        let tabURL = await resolveTabURLString(tabID: tabID, bridge: bridge)
        let domain = URL(string: tabURL)?.host ?? ""
        func findRef(in refs: [PageRef]?) -> PageRef? {
            refs?.first { $0.raw == ref } ?? refs?.first { Self.refMatches($0, target: ref) }
        }
        if let resolved {
            latestRefsByTabID[tabID] =
                (latestRefsByTabID[tabID] ?? []).filter { $0.raw != resolved.raw } + [resolved]
        }
        var matchedRef = resolved ?? findRef(in: latestRefsByTabID[tabID])
        if matchedRef == nil, place.found == nil {
            // Outlining a page again would give the number to another element.
            let isOutlined = latestGenerationByTabID[tabID] != nil
            guard !isOutlined || isBindingValid(tabID: tabID, ref: ref) else {
                throw Self.invalid("\(ref) is not in the tab's last snapshot. Take a fresh snapshot.")
            }
            for interactiveOnly in [true, false] where matchedRef == nil && !isOutlined {
                if let snap = try? await bridge.snapshot(
                    tabID: tabID, interactiveOnly: interactiveOnly, showHidden: false, selector: nil, rootRef: nil)
                {
                    await recordSnapshot(snap, tabID: tabID, rootRef: nil, context: context)
                    matchedRef = findRef(in: latestRefsByTabID[tabID])
                }
            }
        }
        let expectedGeneration =
            resolved?.generation ?? (place.found != nil ? nil : latestGenerationByTabID[tabID])
        let resolvedRef = matchedRef?.raw ?? ref
        let isClick = action == "click" || action == "doubleclick"
        let mutates = !["hover", "focus", "scroll", "rightclick"].contains(action)
        let actionRoles: Set<String> = ["button", "link", "menuitem", "option", "tab"]
        let buttonName =
            matchedRef.flatMap { $0.isSubmitLike || actionRoles.contains($0.role.lowercased()) ? $0.name : nil } ?? ""
        let targetName = (isClick || action == "press") ? (matchedRef?.name ?? "") : buttonName
        let isIrreversible = mutates && Self.grantsAccessOrDeletesAccount(targetName: buttonName)
        let activates = isClick || keys?.activates == true
        let isSubmit =
            mutates
            && (Self.isSubmitSendOrDelete(
                action: action, ref: resolvedRef, targetName: targetName, text: text,
                isLink: matchedRef?.role.lowercased() == "link")
                || matchedRef?.isSubmitLike == true || (activates && matchedRef == nil)
                || keys?.activatesAnotherControl == true
                || (keys?.sends == true && matchedRef.map(Self.sendsOnEnter) == true))
        let targetOrigin =
            matchedRef?.isInOtherSite == true
            ? matchedRef?.origin.lowercased() : Self.strictCanonicalOrigin(forURLString: tabURL)
        if mutates {
            let link = activates ? matchedRef?.href.flatMap(URL.init(string:)) : nil
            if let link, link.scheme?.hasPrefix("http") == true {
                try await authorizeOutboundURL(link, toolName: toolName, context: context)
            }
            let control = matchedRef.map {
                AgentPaymentCheck.Control(name: $0.name, role: $0.role, isSubmit: $0.isSubmitLike)
            }
            var (pays, amount): (Bool, String?) = (false, nil)
            if isClick || ["press", "drag", "submit"].contains(action) {
                let check = await paymentCheck(tabID: tabID, tabURL: tabURL, bridge: bridge)
                pays =
                    (check ?? AgentPaymentCheck(url: tabURL, title: "", text: "", hasCardFields: false))
                    .pays(action: isClick || action == "drag" ? "click" : action, text: text, control: control)
                    || link.map(AgentPaymentCheck.pays(opening:)) == true
                amount = pays ? check?.amount : nil
            }
            let isOwnAddress = Self.isAddress(text) && matchedRef.map { Self.takesAddress($0.name) } == true
            let carried =
                action == "upload" || isOwnAddress
                ? nil
                : signedInTextCarried(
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
                signedInTextSource: carried?.site,
                reason: carried?.reason(to: domain))
            if pays || isIrreversible || isSubmit || downloads {
                try await requireHighImpactGrant(request, tabID: tabID, ref: resolvedRef, context: context)
            } else if try await authorize(request, asksAlways: false, context: context) {
                if let targetOrigin { approvedOrigins.insert(targetOrigin) }
            }
            // Only the person's own yes outlasts Full Access.
            if let carried, let targetOrigin, !(await context.currentPermissions().hasFullAccess) {
                approvedTextRoutes.insert(TextRoute(source: carried.site, target: targetOrigin))
            }
        }
        if matchedRef?.isSensitive == true { markCredentialed(origin: targetOrigin) }
        try await checkStillAllowed(toolName, context: context)
        try await refuseTakenOut(tabID)
        let clearFirst = clearFirstOverride ?? (trimmed == "fill")
        let outcome: Result<AgentActResult, any Error>
        do {
            outcome = .success(
                try await bridge.act(
                    tabID: tabID, ref: resolvedRef, action: action, text: text,
                    clearFirst: clearFirst, expectedGeneration: expectedGeneration, place: place))
        } catch { outcome = .failure(error) }
        let complaint: String? =
            switch outcome {
            case .success(let result): result.ok ? nil : result.detail
            case .failure(let error): "\(error)"
            }
        // A point is a place on the page as it was, so nothing found again is at it.
        if let complaint, resolved == nil, place.at == nil, Self.isStaleRefMessage(complaint),
            let fresh = await freshTarget(for: matchedRef, fallback: fallback, tabID: tabID, bridge: bridge)
        {
            return try await performValidatedAction(
                toolName: toolName, tabID: tabID, ref: fresh.raw, rawAction: rawAction, text: text,
                clearFirstOverride: clearFirstOverride, place: AgentActPlace(to: place.to, toRef: place.toRef),
                bridge: bridge, context: context, resolved: fresh)
        }
        let result = try outcome.get()
        if result.ok { invalidatePendingGrantsOnMutation() }
        return result
    }
    private func tabToUse(
        from args: [String: Any], uses context: AgentPolicyContext? = nil
    ) async throws -> (any OhmBrowserBridge, UUID) {
        let bridge = try requireBridge()
        return (bridge, try await resolveAndAuthorizeTabID(from: args, bridge: bridge, uses: context))
    }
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
                    $0.id.uuidString.lowercased().hasPrefix(prefix) && isServed($0)
                }
                guard matches.count == 1 else {
                    throw Self.invalid(
                        matches.isEmpty
                            ? "Invalid 'tabID': no open tab starts with '\(raw)'"
                            : "Ambiguous 'tabID': multiple open tabs start with '\(raw)'")
                }
                candidateID = matches[0].id
            } else {
                throw Self.invalid("Invalid 'tabID'")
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
            // Another device reaches every tab this Mac shares with it, also after it opened one of its own.
            if remote == nil, !attachedTabIDs.isEmpty, !attachedTabIDs.contains(candidateID) {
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
            guard grantedTabIDs.isEmpty else { throw AgentDispatchError.tabOutOfScope(tabID: candidateID) }
            return candidateID
        }
        let name = tab.title.isEmpty ? URL(string: tab.urlString)?.host ?? "tab" : tab.title
        if await context.currentPermissions().hasFullAccess {
            guard Self.rawTabID(args) != nil else {
                throw Self.blocked(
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
                reason: "Agents work in tabs of their own unless you let them use one of yours."),
            asksAlways: true, context: context)
        grantedTabIDs.insert(tab.id)
        return candidateID
    }
    private func tabMeant(by args: [String: Any], bridge: any OhmBrowserBridge, acts: Bool) async -> UUID? {
        let tabs = await visibleTabs(on: bridge)
        let used = usedTab.flatMap { u in tabs.contains { $0.id == u.id } ? u : nil }
        if args["ref"] != nil || args["selector"] != nil || args["role"] != nil || args["name"] != nil
            || args["actions"] != nil, let outlinedTabID,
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
    func readableTab(_ id: UUID, bridge: any OhmBrowserBridge) async throws -> AgentTabSummary {
        try await refuseTakenOut(id)
        guard let tab = await bridge.listTabs(includePrivate: true).first(where: { $0.id == id }) else {
            if await isTabOwnedByOtherAgent?(id) == true {
                throw AgentDispatchError.tabOwnedByAnotherAgent(tabID: id)
            }
            throw AgentDispatchError.tabClosed(address: readAddresses[id])
        }
        guard !tab.isPrivate else { throw AgentDispatchError.privateSpaceReadBlocked }
        guard isServed(tab) else { throw AgentDispatchError.tabClosed(address: nil) }
        readAddresses[id] = servedAddress(of: tab)
        Self.reachedTabs?.ids.withLock { _ = $0.insert(id) }
        if !hiddenCopyIDs.contains(id) { usedTab = (id, true) }
        return tab
    }
    private func ensureStillReadable(_ id: UUID, bridge: any OhmBrowserBridge) async throws {
        try await refuseTakenOut(id)
        guard let tab = await bridge.listTabs(includePrivate: true).first(where: { $0.id == id }) else {
            throw AgentDispatchError.tabClosed(address: nil)
        }
        guard !tab.isPrivate else { throw AgentDispatchError.privateSpaceReadBlocked }
        guard isServed(tab) else { throw AgentDispatchError.tabClosed(address: nil) }
    }
    private func refuseTakenOut(_ id: UUID) async throws {
        var gate = AgentTabGate()
        gate.look(isOwn: false, isGranted: false, isTakenOut: await bridge?.takenOutTabs().contains(id) ?? false)
        guard gate.read() else { throw AgentDispatchError.tabTakenOut }
    }
    private func asksFor(_ tab: AgentTabSummary) -> Bool {
        guard let personRequest else { return false }
        let words = Self.wordBoundaryText(personRequest)
        let names = { (phrases: [String]) in phrases.contains { words.contains(" \($0) ") } }
        if names(["my tabs", "all tabs", "open tabs", "other tabs"]) { return true }
        if tab.isActive, names(["this tab", "this page", "current tab", "current page"]) { return true }
        let label =
            (URL(string: tab.urlString).map { PublicSuffix.etldPlusOne(for: $0) } ?? "")
            .split(separator: ".").first.map(String.init) ?? ""
        let title = Self.wordBoundaryText(tab.customTitle ?? tab.title)
        guard words.contains(" tab ") || words.contains(" tabs ") || words.contains(" my ") else { return false }
        return label.count > 2 && words.contains(" \(label) ") || title.count > 6 && words.contains(title)
    }
    private func resolveTabURLString(tabID: UUID, bridge: any OhmBrowserBridge) async -> String {
        await visibleTabs(on: bridge).first(where: { $0.id == tabID })?.urlString ?? ""
    }
    private static func boundedExcerpt(_ text: String, maxChars: Int) -> String {
        guard maxChars > 0 else { return "" }
        guard text.count > maxChars else { return text }
        guard maxChars > 1 else { return "…" }
        let cut = text.prefix(maxChars - 1)
        let midpoint = cut.index(cut.startIndex, offsetBy: maxChars / 2)
        let piece = cut.lastIndex(of: "\n").flatMap { $0 >= midpoint ? cut[..<$0] : nil } ?? cut
        let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed.isEmpty ? String(cut) : trimmed) + "…"
    }
    private static func encodeNote(_ file: MemoryNoteFile, from offset: Int, maxChars: Int = noteChars) -> String {
        encodeNote(
            ["id": file.metadata.id, "path": file.path.relativePath, "title": file.title], content: file.body,
            from: offset, maxChars: maxChars)
    }
    /// A note whole, or in parts when it is too long for one answer to reach an agent.
    private static func encodeNote(
        _ about: [String: Any], content: String, from offset: Int, maxChars: Int = noteChars
    ) -> String {
        let rest = content.dropFirst(offset)
        var end = rest.startIndex
        var takenChars = 0
        var utf8Bytes = 0
        while end < rest.endIndex, takenChars < maxChars {
            let next = rest.index(after: end)
            let charBytes = rest[end..<next].utf8.count
            if takenChars > 0, utf8Bytes + charBytes > noteMaxUTF8Bytes { break }
            utf8Bytes += charBytes
            takenChars += 1
            end = next
        }
        var note = about
        note["content"] = String(rest[..<end])
        if end < rest.endIndex { note["nextOffset"] = offset + takenChars }
        return json(note)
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

    /// What a question about a step of signing in that only the person can do is called (kept for archived chats).
    public static let signInTool = "browser_wait_for_sign_in"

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
        var (out, afterLowercase) = (" ", false)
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
        return out.last == " " ? out : out + " "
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
    private static func str(_ k: String, _ a: [String: Any]) -> String? { a[k] as? String }
    private static func flag(_ k: String, _ a: [String: Any], _ d: Bool = false) -> Bool { a[k] as? Bool ?? d }
    private static func int(_ k: String, _ a: [String: Any]) -> Int? { intArg(a[k]) }
    private static func dbl(_ k: String, _ a: [String: Any]) -> Double? { doubleArg(a[k]) }
    private static func req(_ k: String, _ a: [String: Any]) throws -> String { try string(k, in: a) }
    private static func uuid(_ k: String, _ a: [String: Any]) throws -> UUID { try uuidArg(k, in: a) }
    private static func json(_ obj: [String: Any]) -> String { OhmJSON.string(obj) }
    private static func invalid(_ message: String) -> AgentDispatchError { .invalidArguments(message) }
    private static func blocked(_ message: String) -> AgentDispatchError { .blockedByPolicy(message) }
    private static func string(_ name: String, in args: [String: Any]) throws -> String {
        guard let value = args[name] as? String else { throw Self.invalid("Missing '\(name)'") }
        return value
    }
    private static func optionalNonEmpty(_ raw: String?) -> String? { raw.flatMap { $0.isEmpty ? nil : $0 } }
    private static func optionalTrimmed(_ raw: String?) -> String? { optionalNonEmpty(trimmed(raw)) }
    private static func requiredEnumArg<T: RawRepresentable>(
        _ key: String, in args: [String: Any], error: String
    ) throws -> T where T.RawValue == String {
        guard let value = T(rawValue: try string(key, in: args)) else { throw Self.invalid(error) }
        return value
    }
    private static func optionalEnumArg<T: RawRepresentable>(
        _ key: String, in args: [String: Any], error: String
    ) throws -> T? where T.RawValue == String {
        guard let raw = args[key] else { return nil }
        guard let str = raw as? String, let value = T(rawValue: str) else { throw Self.invalid(error) }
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
        var (kept, used) = ([String](), 0)
        for p in cleaned {
            let extra = kept.isEmpty ? p.count : (2 + p.count)
            guard used + extra <= budget else { break }
            kept.append(p)
            used += extra
        }
        if kept.isEmpty, let first = cleaned.first {
            let prefix = first.prefix(budget)
            let clipped = prefix.lastIndex(where: \.isWhitespace).map { prefix[..<$0] } ?? prefix
            let trimmed = String(clipped).trimmingCharacters(in: .whitespacesAndNewlines)
            kept.append(trimmed.isEmpty ? String(prefix) : trimmed)
        }
        return kept.joined(separator: "\n\n") + "\n\n" + footer
    }
    static func compactSnapshotTree(
        _ tree: String, maxChars: Int = 4000, footer: String = "... (truncated; call browser_snapshot for full tree)"
    ) -> String {
        guard tree.count > maxChars else { return tree }
        let prefix = tree.prefix(max(0, maxChars - footer.count - 1))
        return String(prefix.lastIndex(of: "\n").map { prefix[..<$0] } ?? prefix) + "\n" + footer
    }
    static func humanSensitiveURLApprovalTitle(for url: URL) -> String {
        let host = optionalNonEmpty(url.host) ?? "this site"
        let lower = url.path.lowercased()
        if ["checkout", "pay", "billing"].contains(where: { lower.contains($0) }) { return "Open checkout on \(host)" }
        if ["login", "signin", "oauth", "auth"].contains(where: { lower.contains($0) }) {
            return "Open the sign-in page on \(host)"
        }
        return "Open \(host)"
    }
    static func paymentApprovalTitle(amount: String?, targetName: String?, domain: String) -> String {
        let site = domain.isEmpty ? "this site" : domain
        let press = optionalTrimmed(targetName).map { " (“\($0)”)" } ?? ""
        return amount.map { "Pay \($0) on \(site)\(press)" } ?? "Pay on \(site)\(press)"
    }
    static func humanActionApprovalTitle(
        action: String, targetName: String?, domain: String, isIrreversible: Bool
    ) -> String {
        let host = domain.isEmpty ? "this site" : domain
        let clean = trimmed(targetName)
        let isOrder = clean.isEmpty || ["order", "pay", "checkout"].contains { clean.lowercased().contains($0) }
        if isIrreversible && isOrder { return "Place order on \(host)" }
        let target = clean.isEmpty ? "" : " \u{201C}\(clean)\u{201D}"
        switch action.lowercased() {
        case "click": return clean.isEmpty ? "Continue on \(host)" : "Click\(target) on \(host)"
        case "type", "fill": return clean.isEmpty ? "Type on \(host)" : "Type into\(target) on \(host)"
        case "submit", "press": return clean.isEmpty ? "Submit on \(host)" : "Submit\(target) on \(host)"
        default: return clean.isEmpty ? "Continue on \(host)" : "Use\(target) on \(host)"
        }
    }
    private static func refMatches(_ candidate: PageRef, target: String) -> Bool {
        candidate.raw == target || shortRef(candidate) == target
    }
    private static func shortRef(_ ref: PageRef) -> String {
        (ref.frameID == 0 ? "e" : "f\(ref.frameID)e") + "\(ref.elementIndex)"
    }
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
    private func offersSignOut(in tabID: UUID) async -> Bool {
        (try? await bridge?.evaluateReadOnly(tabID: tabID, expression: SignedInSigns.pageQuery)) == "yes"
    }
    private func recordText(_ text: String, url: String, isSignedIn: Bool, links: [String]) {
        if let file = URL(string: url), file.isFileURL {
            return signedInText.record(text, fromFile: file.lastPathComponent, links: links)
        }
        guard let origin = Self.strictCanonicalOrigin(forURLString: url),
            isSignedIn || credentialedOrigins.contains(origin)
        else { return }
        markCredentialed(origin: origin)
        signedInText.record(text, from: origin, links: links)
    }
    private func recordReadOrigin(_ origin: String?) {
        scopeTaintGate.markReadUntrusted()
        if let origin { lastReadOrigin = origin }
    }
    private func markCredentialed(origin: String?) {
        scopeTaintGate.markReadCredentialed()
        guard let canonical = origin.flatMap(Self.strictCanonicalOrigin(forURLString:)) else { return }
        credentialedOrigins.removeAll { $0 == canonical }
        credentialedOrigins.append(canonical)
    }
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
        return (value as? String).flatMap { Double(trimmed($0)) }.flatMap { $0.isFinite ? $0 : nil }
    }
    static func intArg(_ value: Any?) -> Int? {
        guard !isBoolean(value) else { return nil }
        if let i = value as? Int { return i }
        if let s = value as? String { return Int(trimmed(s)) }
        guard let d = finiteNumber(value), d >= Double(Int.min), d < Double(Int.max) else { return nil }
        return Int(d)
    }
    static func doubleArg(_ value: Any?) -> Double? { isBoolean(value) ? nil : finiteNumber(value) }
    private static func validateBrowserArguments(toolName: String, args: [String: Any]) throws {
        guard let valid = AgentToolCatalog.validBrowserArguments[toolName] else { return }
        let unknown = args.keys.filter { !valid.contains($0) }.sorted()
        guard !unknown.isEmpty else { return }
        var hints: [String] = []
        let action = (str("action", args) ?? "").lowercased()
        for bad in unknown {
            if bad == "tab" && valid.contains("tabID") {
                hints.append("Did you mean 'tabID'?")
            } else if bad == "key" && toolName == "browser_act" {
                hints.append(action == "press" ? "press uses 'text' for the key name." : "Did you mean 'text'?")
            } else if bad == "rootRef" && toolName == "browser_snapshot" {
                hints.append("Did you mean 'ref'?")
            } else if bad == "value" && toolName == "browser_act" {
                hints.append("Did you mean 'text'?")
            } else if bad == "url" && toolName == "browser_act" {
                hints.append("browser_act acts on a tab; use browser_navigate for URLs.")
            } else if let close = valid.sorted().min(by: { editDistance(bad, $0) < editDistance(bad, $1) }),
                editDistance(bad, close) <= 2
            {
                hints.append("Did you mean '\(close)'?")
            }
        }
        let hintText = hints.isEmpty ? "" : " " + hints.joined(separator: " ")
        let expected = valid.filter { $0 != "tabId" && $0 != "tab_id" && $0 != "includeRefs" }.sorted()
            .joined(separator: ", ")
        throw Self.invalid(
            "Unknown argument(s) for \(toolName): \(unknown.joined(separator: ", ")).\(hintText) Valid arguments: \(expected)."
        )
    }
    static func isEmptyStartPage(_ rawURL: String) -> Bool {
        let lower = trimmed(rawURL).lowercased()
        return lower.isEmpty || lower == "about:blank" || lower == "ohm://start" || lower == "ohm://newtab"
    }
    /// Whether the person told the agent to remember something. "Do you remember" and "I can't remember" don't,
    /// so they do not override the preference to turn off automatic learning.
    static func isExplicitRememberRequest(_ rawRequest: String?) -> Bool {
        guard let lower = rawRequest?.lowercased().replacingOccurrences(of: "’", with: "'") else { return false }
        let asksToRemember =
            #"(?m)(?:^|[.!?,;:]|\b(?:please|and|also|always|you to|(?:can|could|would|will) you))\s*remember\b"#
        return lower.range(of: asksToRemember, options: .regularExpression) != nil
            || ["don't forget", "dont forget", "keep in mind", "save to memory", "note that"]
                .contains { lower.contains($0) }
    }
    /// Words that say who a note is about or join its others, which an agent adds as it puts the person's words in order.
    private static let noteFramingWords: Set<String> = [
        "a", "an", "and", "are", "as", "at", "be", "for", "from", "has", "have", "her", "his", "i", "in", "is", "it",
        "its", "like", "likes", "me", "my", "of", "on", "or", "our", "person", "prefer", "preference", "prefers",
        "that", "the", "their", "they", "this", "to", "user", "user's", "users", "want", "wants", "we", "with",
    ]
    /// Whether the person said every word of `note` that carries meaning, so none of it comes from a page.
    static func isGrounded(_ note: String, in request: String?) -> Bool {
        let said = Set(noteWords(request ?? ""))
        let meant = noteWords(note).filter { !noteFramingWords.contains($0) }
        return !meant.isEmpty && meant.allSatisfy { word in said.contains { isSameWord(word, $0) } }
    }
    private static func noteWords(_ text: String) -> [String] {
        let plain = text.replacingOccurrences(of: "’", with: "'")
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        var words: [String] = []
        plain.enumerateSubstrings(in: plain.startIndex..., options: .byWords) { word, _, _, _ in
            if let word { words.append(word) }
        }
        return words
    }
    /// Whether two words are one but for an ending, as "invoice" and "invoices" are. Names of sites and numbers match
    /// only whole.
    private static func isSameWord(_ one: String, _ other: String) -> Bool {
        if one == other { return true }
        let (short, long) = one.count < other.count ? (one, other) : (other, one)
        return short.count >= 4 && long.allSatisfy(\.isLetter) && long.hasPrefix(short)
            && ["s", "es", "d", "ed", "ing"].contains(String(long.dropFirst(short.count)))
    }
    static func listLimit(_ value: Any?, defaultLimit: Int = 50) -> Int {
        min(max(intArg(value) ?? defaultLimit, 1), 200)
    }
    private func decodeArguments(_ raw: String) throws -> [String: Any] {
        let trimmed = Self.trimmed(raw)
        if trimmed.isEmpty { return [:] }
        guard let data = trimmed.data(using: .utf8),
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw Self.invalid("Arguments must be a JSON object") }
        return obj
    }
    private static func toolSignature(for def: AgentToolDefinition) -> String {
        guard let schema = OhmJSON.parseObject(def.inputSchemaJSON),
            let props = schema["properties"] as? [String: Any], !props.isEmpty
        else { return "\(def.name)()" }
        let required = Set((schema["required"] as? [String]) ?? [])
        let parts = props.keys.sorted { lhs, rhs in
            let lReq = required.contains(lhs)
            let rReq = required.contains(rhs)
            return lReq != rReq ? lReq : lhs < rhs
        }.map { key -> String in
            let opt = required.contains(key) ? "" : "?"
            if let prop = props[key] as? [String: Any], let vals = prop["enum"] as? [String], vals.count <= 6 {
                return "\(key)\(opt):\(vals.joined(separator: "|"))"
            }
            return "\(key)\(opt)"
        }
        return "\(def.name)(\(parts.joined(separator: ", ")))"
    }

    private static let compactREPLDescription =
        "Run sandboxed JS (page, tabs, withTab, fs). Helpers: computer(), batch(), copy(), evaluate(), console(), network(), inspect(), transcript(), media(), menu(), tabs.focus(), spaces(), adblock(), vault.newPassword()."

    private func executeToolSearch(args: [String: Any], context: AgentPolicyContext) async throws -> String {
        let queries: [String]
        let isExplicitBatch: Bool
        if let list = args["queries"] as? [String], !list.isEmpty {
            queries = list
            isExplicitBatch = true
        } else if let single = Self.optionalTrimmed(Self.str("query", args)), !single.isEmpty {
            queries = [single]
            isExplicitBatch = false
        } else {
            queries = ["*"]
            isExplicitBatch = false
        }
        let permissionMode = await context.currentPermissions().mode
        let detail = Self.trimmed(Self.str("detail", args)).lowercased()
        let wantsFull = detail == "full"
        let eligible = AgentToolCatalog.allTools.filter {
            guard allowedToolNames?.contains($0.name) ?? true, !context.excludedToolNames.contains($0.name) else {
                return false
            }
            if AgentToolCatalog.selfHealToolNames.contains($0.name) {
                guard context.allowInternalAskTools, !context.isPrivateSpace else { return false }
                if $0.name == "ohm_repair", permissionMode == .look { return false }
            }
            return true
        }
        let eligibleByName = Dictionary(uniqueKeysWithValues: eligible.map { ($0.name.lowercased(), $0) })
        let deferred = eligible.filter { AgentToolCatalog.deferredToolNames.contains($0.name) }

        func fullDescription(for def: AgentToolDefinition) -> String {
            let base = pack.description(ofTool: def.name)
            return def.name == "browser_repl" ? "\(base)\n\(OhmJSREPL.helperDocs)" : base
        }
        func compactDescription(for def: AgentToolDefinition) -> String {
            if def.name == "browser_repl" { return Self.compactREPLDescription }
            let raw = pack.description(ofTool: def.name).replacingOccurrences(of: "\n", with: " ")
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let dot = trimmed.firstIndex(of: "."), trimmed.distance(from: trimmed.startIndex, to: dot) <= 110 {
                return String(trimmed[...dot])
            }
            return trimmed.count > 110 ? String(trimmed.prefix(109)) + "…" : trimmed
        }

        if queries.contains(where: { Self.trimmed($0) == "*" || Self.trimmed($0).lowercased() == "all" }) {
            let summaries = deferred.map { def -> [String: String] in
                let desc =
                    pack.description(ofTool: def.name)
                    .split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
                let short = desc.count > 56 ? String(desc.prefix(55)) + "…" : desc
                return ["name": def.name, "description": short]
            }
            return Self.json(["tools": summaries])
        }

        let aliases: [String: [String]] = [
            "repl": ["browser_repl"],
            "js": ["browser_repl"],
            "javascript": ["browser_repl"],
            "console": ["browser_repl"],
            "network": ["browser_repl"],
            "inspect": ["browser_repl"],
            "transcript": ["browser_repl"],
            "captions": ["browser_repl"],
            "media": ["browser_repl"],
            "video": ["browser_repl"],
            "audio": ["browser_repl"],
            "menu": ["browser_repl"],
            "download": ["watch", "browser_repl"],
            "downloads": ["browser_repl", "watch"],
            "history": ["browser_repl", "activity"],
            "evaluate": ["browser_repl"],
            "batch": ["browser_repl"],
            "spaces": ["browser_repl"],
            "adblock": ["browser_repl", "ohm_diagnose"],
            "shot": ["browser_screenshot"],
            "capture": ["browser_screenshot"],
            "image": ["browser_screenshot"],
            "pdf": ["browser_screenshot"],
            "screenshot": ["browser_screenshot"],
            "captcha": ["browser_show"],
            "2fa": ["browser_show"],
            "mfa": ["browser_show"],
            "handoff": ["browser_show"],
            "hand": ["browser_show"],
            "show": ["browser_show"],
            "reload": ["browser_navigate"],
            "chromium": ["browser_navigate"],
            "webkit": ["browser_navigate"],
            "engine": ["browser_navigate"],
            "navigate": ["browser_navigate"],
            "back": ["browser_navigate"],
            "forward": ["browser_navigate"],
            "login": ["browser_login"],
            "passkey": ["browser_login"],
            "signin": ["browser_login"],
            "auth": ["browser_login"],
            "secret": [AgentToolCatalog.requestSecretToolName],
            "token": [AgentToolCatalog.requestSecretToolName],
            "password": ["browser_login", AgentToolCatalog.requestSecretToolName],
            "question": [AgentToolCatalog.askQuestionToolName],
            "ask": [AgentToolCatalog.askQuestionToolName],
            "visual": [AgentToolCatalog.visualsGuideToolName],
            "visuals": [AgentToolCatalog.visualsGuideToolName],
            "chart": [AgentToolCatalog.visualsGuideToolName],
            "diagram": [AgentToolCatalog.visualsGuideToolName],
            "subagent": ["delegate_task", "task_status", "task_cancel"],
            "delegate": ["delegate_task", "orchestrator_capabilities"],
            "parallel": ["delegate_task"],
            "thread": ["thread"],
            "cron": ["schedule_task"],
            "schedule": ["schedule_task"],
            "timer": ["schedule_task"],
            "webhook": ["schedule_task"],
            "pr": ["watch"],
            "watch": ["watch"],
            "sim": ["device"],
            "simulator": ["device"],
            "emulator": ["device"],
            "ios": ["device"],
            "android": ["device"],
            "device": ["device"],
            "mac": ["computer"],
            "desktop": ["computer"],
            "app": ["computer"],
            "window": ["computer"],
            "computer": ["computer"],
            "memory": ["memory"],
            "remember": ["memory"],
            "recall": ["memory"],
            "note": ["memory"],
            "activity": ["activity"],
            "diagnose": ["ohm_diagnose"],
            "repair": ["ohm_repair", "ohm_diagnose"],
            "broken": ["ohm_diagnose"],
            "bug": ["ohm_diagnose"],
            "heal": ["ohm_diagnose", "ohm_repair"],
        ]

        var scoreByName: [String: Int] = [:]
        var order: [String] = []
        func bump(_ name: String, by score: Int) {
            if scoreByName[name] == nil { order.append(name) }
            scoreByName[name, default: 0] += score
        }

        for rawQuery in queries {
            let trimmed = Self.trimmed(rawQuery).lowercased()
            guard !trimmed.isEmpty else { continue }
            if let exact = eligibleByName[trimmed] {
                bump(exact.name, by: 100)
                continue
            }
            let terms = trimmed.split { !$0.isLetter && !$0.isNumber && $0 != "_" }.map(String.init)
            var matchedStrong = false
            for term in terms {
                if let mapped = aliases[term] {
                    for (rank, aliasName) in mapped.enumerated() {
                        if let def = eligibleByName[aliasName] {
                            bump(def.name, by: 60 - rank * 10)
                            matchedStrong = true
                        }
                    }
                }
            }
            var bodyHits: [AgentToolDefinition] = []
            for def in eligible
            where def.name != AgentToolCatalog.toolSearchToolName
                && def.name != AgentToolCatalog.toolCallToolName
            {
                let lowerName = def.name.lowercased()
                let lowerDesc = fullDescription(for: def).lowercased()
                let lowerSchema = def.inputSchemaJSON.lowercased()
                if terms.allSatisfy({ lowerName.contains($0) }) {
                    bump(def.name, by: 50)
                    matchedStrong = true
                } else if !matchedStrong,
                    terms.allSatisfy({
                        lowerName.contains($0) || lowerDesc.contains($0) || lowerSchema.contains($0)
                    })
                {
                    bodyHits.append(def)
                }
            }
            if !matchedStrong {
                for def in bodyHits { bump(def.name, by: 15) }
            }
        }

        let ranked = order.sorted { lhs, rhs in
            let ls = scoreByName[lhs] ?? 0
            let rs = scoreByName[rhs] ?? 0
            return ls != rs ? ls > rs : lhs < rhs
        }
        let limit = (wantsFull || isExplicitBatch) ? ranked.count : 4
        let chosenNames = Array(ranked.prefix(limit))

        let tools = chosenNames.compactMap { name -> [String: Any]? in
            guard let def = eligibleByName[name.lowercased()] else { return nil }
            if wantsFull {
                return OhmMCPProtocol.toolSchemaDictionary(
                    for: def, descriptionOverride: fullDescription(for: def), pack: pack)
            }
            return [
                "name": def.name,
                "sig": Self.toolSignature(for: def),
                "description": compactDescription(for: def),
            ]
        }
        var reply: [String: Any] = ["tools": tools]
        if !wantsFull, let first = chosenNames.first {
            reply["example"] =
                AgentToolCatalog.eagerToolNames.contains(first)
                ? "\(first)({})"
                : #"tool_call({name:"\#(first)",arguments:{}})"#
        }
        if !wantsFull, ranked.count > chosenNames.count {
            reply["more"] = ranked.count - chosenNames.count
        }
        return Self.json(reply)
    }

    private func encodeCodable<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try Self.jsonEncoder.encode(value), as: UTF8.self)
    }
}
