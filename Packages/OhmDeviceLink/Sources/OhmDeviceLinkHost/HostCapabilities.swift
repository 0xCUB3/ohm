import Foundation
import OhmAgentRuntime
import OhmCore
import OhmDeviceLink
import Synchronization

// MARK: - Mac-Only Modular Host Capabilities (Never Linked by iOS!)

/// Tabs & Handoff capability backed by host-supplied callbacks.
/// The host callback returns only shareable non-private tabs and rejects incoming tabs while a Private or locked Space is shown.
public final class TabsLinkCapability: LinkCapability, @unchecked Sendable {
    public let id = "tabs"
    private let fetchShareableTabs: @Sendable () async -> [ShareableTab]
    private let onReceiveSharedTab: @Sendable (SendTabRequest, PeerContext) async -> Bool

    public init(
        fetchShareableTabs: @escaping @Sendable () async -> [ShareableTab],
        onReceiveSharedTab: @escaping @Sendable (SendTabRequest, PeerContext) async -> Bool
    ) {
        self.fetchShareableTabs = fetchShareableTabs
        self.onReceiveSharedTab = onReceiveSharedTab
    }

    public func minimumScope(for method: String) -> DeviceLinkScope { .tabsOnly }

    public func serve(_ call: LinkCall, peer: PeerContext) async throws -> LinkReply {
        switch call.method {
        case "list": return try DeviceLinkCodec.reply(call, await fetchShareableTabs())
        case "send":
            let ok = await onReceiveSharedTab(try DeviceLinkCodec.decode(SendTabRequest.self, from: call), peer)
            return LinkReply(callID: call.callID, ok: ok, errorMessage: ok ? nil : "Rejected non-web URL")
        default: return .failure(callID: call.callID, message: "Unknown tabs method '\(call.method)'")
        }
    }
}

/// Typed request sent over the `"browser"` Device Link capability.
public struct BrowserToolRequest: Codable, Sendable, Equatable {
    // MARK: - Variables

    public let tool: String
    public let arguments: [String: JSONValue]

    public var argumentsJSON: String {
        guard let data = try? JSONEncoder().encode(arguments), let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    /// Every tab the arguments name, by ID or the start of one, under each name the tools take.
    public var targetTabIDs: [String] {
        ["tabID", "tabId", "tab_id"].compactMap { arguments[$0]?.stringValue }
            + (arguments["tabIDs"]?.arrayValue?.compactMap(\.stringValue) ?? [])
    }

    // MARK: - Initializers

    public init(tool: String, arguments: [String: JSONValue] = [:]) {
        (self.tool, self.arguments) = (tool, arguments)
    }
}

/// Typed reply returned by the `"browser"` Device Link capability.
public struct BrowserToolReply: Codable, Sendable, Equatable {
    // MARK: - Variables

    public let isError: Bool
    public let contentJSON: String

    // MARK: - Initializers

    public init(isError: Bool, contentJSON: String) {
        (self.isError, self.contentJSON) = (isError, contentJSON)
    }
}

extension DeviceLinkClient {
    /// Runs one browser tool on the linked Mac, waiting longer than that Mac works on one call.
    public func runBrowserTool(_ request: BrowserToolRequest) async throws -> BrowserToolReply {
        try await call(BrowserToolsLinkCapability.capabilityID, request.tool, request, timeout: 60)
    }
}

/// Remote CLI browser tool capability registered only in the interactive Mac app (never `ohmd`).
/// Allowlists only the 10 CLI browser tools, lists tabs at `.tabsOnly` and does all else at `.approve`, refuses Private
/// or locked Spaces, and bounds how many pages, how long and how large one call may be.
public final class BrowserToolsLinkCapability: LinkCapability {
    // MARK: - Static Variables

    public static let capabilityID = "browser"
    public static let restrictedSpaceMessage = "Private and locked Spaces can’t be driven remotely."
    public static let readOnlyTools: Set<String> = [
        "browser_tabs", "browser_snapshot", "browser_read", "browser_screenshot",
        "browser_console", "browser_network", "browser_inspect",
    ]
    public static let mutatingTools: Set<String> = [
        "browser_open", "browser_navigate", "browser_act",
    ]
    public static let allowedTools: Set<String> = readOnlyTools.union(mutatingTools)
    public static let maxBatchItems = 8
    /// What fits in one frame of the link once encoded for it.
    private static let maxReplyBytes = 3_000_000

    public static func minimumScope(for method: String) -> DeviceLinkScope {
        method == "browser_tabs" ? .tabsOnly : .approve
    }

    // MARK: - Variables

    public let id = BrowserToolsLinkCapability.capabilityID
    private let deadline: Duration
    private let isTargetRestricted: @Sendable (BrowserToolRequest) async -> Bool
    private let onInvoke: @Sendable (BrowserToolRequest, PeerContext) async throws -> BrowserToolReply

    // MARK: - Initializers

    /// `deadline` ends before the calling device stops waiting, so nothing happens here after it gave up.
    public init(
        deadline: Duration = .seconds(50),
        isTargetRestricted: @escaping @Sendable (BrowserToolRequest) async -> Bool = { _ in false },
        onInvoke: @escaping @Sendable (BrowserToolRequest, PeerContext) async throws -> BrowserToolReply
    ) {
        self.deadline = deadline
        self.isTargetRestricted = isTargetRestricted
        self.onInvoke = onInvoke
    }

    // MARK: - Actions

    public func minimumScope(for method: String) -> DeviceLinkScope { Self.minimumScope(for: method) }

    public func serve(_ call: LinkCall, peer: PeerContext) async throws -> LinkReply {
        guard Self.allowedTools.contains(call.method) else {
            return .failure(
                callID: call.callID, message: "Tool '\(call.method)' is not allowed over Device Link.")
        }
        let required = Self.minimumScope(for: call.method)
        guard peer.effectiveScope >= required else {
            return .failure(
                callID: call.callID,
                message: DeviceLinkError.unauthorizedScope(required: required, granted: peer.effectiveScope)
                    .localizedDescription)
        }
        let request: BrowserToolRequest
        if call.payload.isEmpty {
            request = BrowserToolRequest(tool: call.method)
        } else {
            request = try DeviceLinkCodec.decode(BrowserToolRequest.self, from: call)
        }
        guard request.tool == call.method else {
            return .failure(
                callID: call.callID,
                message: "Tool mismatch between method '\(call.method)' and request '\(request.tool)'.")
        }
        for name in ["tabIDs", "urls"] where (request.arguments[name]?.arrayValue?.count ?? 0) > Self.maxBatchItems {
            return .failure(
                callID: call.callID, message: "Pass at most \(Self.maxBatchItems) `\(name)` in one call.")
        }
        if request.tool == "browser_act",
            let rawAction = request.arguments["action"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
            rawAction.lowercased() == "upload"
        {
            return .failure(
                callID: call.callID,
                message: "Uploading local files from this Mac isn’t allowed over Device Link.")
        }
        guard !(await isTargetRestricted(request)) else {
            return .failure(callID: call.callID, message: Self.restrictedSpaceMessage)
        }
        guard let answer = try await answer(to: request, for: peer) else {
            return .failure(callID: call.callID, message: "'\(request.tool)' took too long, so it was stopped.")
        }
        let reply = try DeviceLinkCodec.reply(call, answer)
        guard reply.payload.count <= Self.maxReplyBytes else {
            return .failure(
                callID: call.callID, message: "The answer is too large to send. Ask for fewer pages or a smaller part.")
        }
        return reply
    }

    /// The tool's answer, or nil when the deadline stopped it first.
    private func answer(to request: BrowserToolRequest, for peer: PeerContext) async throws -> BrowserToolReply? {
        try await withThrowingTaskGroup(of: BrowserToolReply?.self) { [deadline, onInvoke] group in
            group.addTask { try await onInvoke(request, peer) }
            group.addTask {
                try await Task.sleep(for: deadline)
                return nil
            }
            defer { group.cancelAll() }
            return try await group.next() ?? nil
        }
    }
}

/// Agent Relay capability routing remote Ask chats into the Mac's native Ask/Harness execution path.
/// Listing and reading chats needs `.tabsOnly`; chatting, steering, stopping and Ask's settings need `.approve`
/// (the Mac's permission mode holds what its agents then do, whoever asked); one-shot `run` keeps requiring `.fullControl`.
public final class AgentRelayCapability: LinkCapability, @unchecked Sendable {
    private static let unavailable = "Chat unavailable on this Mac"
    private static let settingsUnavailable = "Provider settings unavailable on this Mac"

    public let id = "agents"
    private let handler: @Sendable (LinkCall, PeerContext) async throws -> LinkReply

    public init(
        onListChatSessions: @escaping @Sendable () async -> RemoteChatList = { RemoteChatList([]) },
        onFetchChatSession: @escaping @Sendable (UUID) async -> RemoteChatSessionDetail? = { _ in nil },
        onFetchChatSessionRequest: (@Sendable (RemoteChatSessionRequest) async -> RemoteChatSessionDetail?)? = nil,
        onFetchStepWork: @escaping @Sendable (RemoteStepWorkRequest) async -> AgentStepWork? = { _ in nil },
        onFetchFile: @escaping @Sendable (ChatFileRequest) async -> ChatFilePiece? = { _ in nil },
        onSendChatMessage: @escaping @Sendable (RemoteChatSendRequest, PeerContext) async -> RemoteChatSessionDetail? =
            { _, _ in nil },
        onStopChatSession: @escaping @Sendable (UUID, String?, PeerContext) async -> Bool = { _, _, _ in false },
        onRevokeLease: @escaping @Sendable (UUID, PeerContext) async -> Bool = { _, _ in false },
        onRestoreLease: @escaping @Sendable (UUID, PeerContext) async -> Bool = { _, _ in false },
        onChangeChat: @escaping @Sendable (UUID, ChatChange) async -> Bool = { _, _ in false },
        onChangeFolder: @escaping @Sendable (String, ChatFolderSettings) async -> Bool = { _, _ in false },
        onBrowseFolders: @escaping @Sendable (FolderBrowseRequest) async -> FolderListing? = { _ in nil },
        onMoveChat: @escaping @Sendable (ChatMoveRequest, PeerContext) async -> ChatMoveAnswer? = { _, _ in nil },
        onTakePiece: @escaping @Sendable (ChatMovePiece) async -> Bool = { _ in false },
        onTakeChat: @escaping @Sendable (ChatMoveArrival) async -> ChatMoveAnswer? = { _ in nil },
        onHearRoutes: @escaping @Sendable ([LinkRoute], PeerContext) async -> Void = { _, _ in },
        onProvideRoutes: @escaping @Sendable () async -> [LinkRoute] = { [] },
        onPresence: @escaping @Sendable (DevicePresenceReport, PeerContext) async -> Void = { _, _ in },
        onReceipt: @escaping @Sendable (AgentNotificationReceipt, PeerContext) async -> Void = { _, _ in },
        onViewChat: @escaping @Sendable (UUID?, PeerContext) async -> Void = { _, _ in },
        onFetchProviderSettings: @escaping @Sendable (Bool) async -> RemoteProviderSettingsSnapshot? = { _ in nil },
        onUpdateProviderSettings:
            @escaping @Sendable (RemoteProviderSettingsPatch, PeerContext) async -> RemoteProviderSettingsSnapshot? = {
                _, _ in nil
            },
        onWriteTitle: @escaping @Sendable (ChatTitleRequest) async -> String? = { _ in nil },
        onPrepareDelegatedRepo:
            @escaping @Sendable (DelegatedRepoSyncRequest, PeerContext) async -> DelegatedRepoSyncResponse = { _, _ in
                DelegatedRepoSyncResponse(
                    status: .refused, message: "Delegated repository sync isn’t supported on this host.")
            },
        onUploadDelegatedChunk:
            @escaping @Sendable (DelegatedBundleChunkRequest, PeerContext) async -> DelegatedBundleChunkAck? = {
                _, _ in nil
            },
        onExportDelegatedResult:
            @escaping @Sendable (DelegatedResultExportRequest, PeerContext) async -> DelegatedResultExportResponse = {
                _, _ in
                DelegatedResultExportResponse(
                    status: .refused, message: "Delegated result export isn’t supported on this host.")
            },
        onFetchDelegatedChunk:
            @escaping @Sendable (DelegatedResultChunkRequest, PeerContext) async -> DelegatedResultChunkResponse? = {
                _, _ in nil
            },
        onRequestAskAccess: @escaping @Sendable (PeerContext) async -> RemoteAccessUpgradeResponse = { peer in
            RemoteAccessUpgradeResponse(
                approved: peer.effectiveScope >= .approve, grantedScope: peer.effectiveScope,
                message: peer.effectiveScope >= .approve
                    ? nil : "Agents access requests aren’t supported on this host.")
        },
        onRunRemoteAsk: @escaping @Sendable (RemoteAskRequest, PeerContext) async -> RemoteAskResponse
    ) {
        self.handler = { call, peer in
            switch call.method {
            case "run":
                let response = await onRunRemoteAsk(try DeviceLinkCodec.decode(RemoteAskRequest.self, from: call), peer)
                return LinkReply(
                    callID: call.callID, ok: response.accepted, payload: try DeviceLinkCodec.encode(response))
            case "sessions":
                var list = await onListChatSessions()
                list.allowsRemoteTakeover = peer.allowsRemoteTakeover
                return try DeviceLinkCodec.reply(call, list)
            case "session":
                return try await Self.optional(call, RemoteChatSessionRequest.self) { req in
                    if let onFetchChatSessionRequest {
                        return await onFetchChatSessionRequest(req)
                    }
                    return await onFetchChatSession(req.sessionID)
                }
            case "work": return try await Self.optional(call, RemoteStepWorkRequest.self, onFetchStepWork)
            case "file": return try await Self.optional(call, ChatFileRequest.self, onFetchFile)
            case "send":
                return try await Self.optional(call, RemoteChatSendRequest.self) { await onSendChatMessage($0, peer) }
            case "stop": return try await Self.bool(call) { await onStopChatSession($0.sessionID, $0.turnID, peer) }
            case "revokeLease": return try await Self.bool(call) { await onRevokeLease($0.sessionID, peer) }
            case "restoreLease": return try await Self.bool(call) { await onRestoreLease($0.sessionID, peer) }
            case "change":
                return try await Self.ack(call, RemoteChatChangeRequest.self) {
                    await onChangeChat($0.sessionID, $0.change)
                }
            case "changeFolder":
                return try await Self.ack(call, RemoteFolderChangeRequest.self) {
                    await onChangeFolder($0.path, $0.settings)
                }
            case "browseFolders": return try await Self.optional(call, FolderBrowseRequest.self, onBrowseFolders)
            case "moveChat": return try await Self.optional(call, ChatMoveRequest.self) { await onMoveChat($0, peer) }
            case "movePiece": return try await Self.ack(call, ChatMovePiece.self, onTakePiece)
            case "takeChat": return try await Self.optional(call, ChatMoveArrival.self, onTakeChat)
            case "routes":
                let safe = Self.safeRoutes(try DeviceLinkCodec.decode([LinkRoute].self, from: call))
                if !safe.isEmpty { await onHearRoutes(safe, peer) }
                return try DeviceLinkCodec.reply(call, Self.safeRoutes(await onProvideRoutes()))
            case AgentNotificationEvent.presenceMethod:
                await onPresence(try DeviceLinkCodec.decode(DevicePresenceReport.self, from: call), peer)
                return LinkReply(callID: call.callID)
            case AgentNotificationEvent.receiptMethod:
                await onReceipt(try DeviceLinkCodec.decode(AgentNotificationReceipt.self, from: call), peer)
                return LinkReply(callID: call.callID)
            case "view":
                await onViewChat(try DeviceLinkCodec.decode(UUID?.self, from: call), peer)
                return LinkReply(callID: call.callID)
            case "settings":
                let req = (try? DeviceLinkCodec.decode(RemoteProviderSettingsRequest.self, from: call)) ?? .init()
                return try DeviceLinkCodec.optionalReply(
                    call, await onFetchProviderSettings(req.forceRefresh)?.redactedForRemote(),
                    unavailable: Self.settingsUnavailable)
            case "updateSettings":
                let patch = try DeviceLinkCodec.decode(RemoteProviderSettingsPatch.self, from: call)
                let localOnly = patch.localOnlyRemoteFields
                guard localOnly.isEmpty else {
                    return .failure(
                        callID: call.callID,
                        message: "Modifying \(localOnly.joined(separator: ", ")) can only be changed on that Mac.")
                }
                return try DeviceLinkCodec.optionalReply(
                    call, await onUpdateProviderSettings(patch, peer)?.redactedForRemote(),
                    unavailable: Self.settingsUnavailable)
            case "title":
                let req = try DeviceLinkCodec.decode(ChatTitleRequest.self, from: call)
                return try DeviceLinkCodec.reply(call, await onWriteTitle(req))
            case DelegatedGitWire.prepareMethod:
                guard peer.effectiveScope >= .approve else {
                    return .failure(
                        callID: call.callID,
                        message: DeviceLinkError.unauthorizedScope(required: .approve, granted: peer.effectiveScope)
                            .localizedDescription)
                }
                let req = try DeviceLinkCodec.decode(DelegatedRepoSyncRequest.self, from: call)
                return try DeviceLinkCodec.reply(call, await onPrepareDelegatedRepo(req, peer))
            case DelegatedGitWire.uploadChunkMethod:
                guard peer.effectiveScope >= .approve else {
                    return .failure(
                        callID: call.callID,
                        message: DeviceLinkError.unauthorizedScope(required: .approve, granted: peer.effectiveScope)
                            .localizedDescription)
                }
                let chunk = try DeviceLinkCodec.decode(DelegatedBundleChunkRequest.self, from: call)
                guard chunk.offset >= 0, chunk.data.count <= DelegatedGitWire.maxChunkBytes,
                    chunk.offset <= DelegatedGitWire.maxBundleBytes - chunk.data.count
                else {
                    return .failure(callID: call.callID, message: "Bundle chunk exceeds allowed bounds.")
                }
                return try DeviceLinkCodec.optionalReply(
                    call, await onUploadDelegatedChunk(chunk, peer), unavailable: "Bundle transfer unavailable.")
            case DelegatedGitWire.fetchResultMethod:
                guard peer.effectiveScope >= .approve else {
                    return .failure(
                        callID: call.callID,
                        message: DeviceLinkError.unauthorizedScope(required: .approve, granted: peer.effectiveScope)
                            .localizedDescription)
                }
                let req = try DeviceLinkCodec.decode(DelegatedResultExportRequest.self, from: call)
                return try DeviceLinkCodec.reply(call, await onExportDelegatedResult(req, peer))
            case DelegatedGitWire.fetchResultChunkMethod:
                guard peer.effectiveScope >= .approve else {
                    return .failure(
                        callID: call.callID,
                        message: DeviceLinkError.unauthorizedScope(required: .approve, granted: peer.effectiveScope)
                            .localizedDescription)
                }
                let req = try DeviceLinkCodec.decode(DelegatedResultChunkRequest.self, from: call)
                guard req.offset >= 0, req.maxBytes > 0, req.maxBytes <= DelegatedGitWire.maxChunkBytes else {
                    return .failure(callID: call.callID, message: "Bundle chunk request exceeds allowed bounds.")
                }
                return try DeviceLinkCodec.optionalReply(
                    call, await onFetchDelegatedChunk(req, peer), unavailable: "Bundle export unavailable.")
            case "requestAccess":
                let response =
                    peer.effectiveScope >= .approve
                    ? RemoteAccessUpgradeResponse(approved: true, grantedScope: peer.effectiveScope)
                    : await onRequestAskAccess(peer)
                return try DeviceLinkCodec.reply(call, response)
            default: return .failure(callID: call.callID, message: "Unknown agents method '\(call.method)'")
            }
        }
    }

    public func minimumScope(for method: String) -> DeviceLinkScope {
        switch method {
        case "list", "sessions", "session", "work", "file", "settings", "requestAccess", "view", "routes": .tabsOnly
        case "send", "stop", "revokeLease", "restoreLease", "change", "changeFolder", "browseFolders", "moveChat",
            "movePiece", "takeChat", "updateSettings", "title",
            DelegatedGitWire.prepareMethod, DelegatedGitWire.uploadChunkMethod,
            DelegatedGitWire.fetchResultMethod, DelegatedGitWire.fetchResultChunkMethod:
            .approve
        case AgentNotificationEvent.presenceMethod, AgentNotificationEvent.receiptMethod: AgentNotificationEvent.scope
        case "run": .fullControl
        default: .tabsOnly  // The handler rejects unknown methods at every scope.
        }
    }

    public func serve(_ call: LinkCall, peer: PeerContext) async throws -> LinkReply { try await handler(call, peer) }

    private static func safeRoutes(_ routes: [LinkRoute]) -> [LinkRoute] {
        Array(routes.lazy.filter(\.staysInOwnNetworks).prefix(8))
    }

    private static func optional<Req: Decodable, Res: Encodable>(
        _ call: LinkCall, _ type: Req.Type, _ body: (Req) async -> Res?
    ) async throws -> LinkReply {
        let value = await body(try DeviceLinkCodec.decode(type, from: call))
        return try DeviceLinkCodec.optionalReply(call, value, unavailable: unavailable)
    }

    private static func ack<Req: Decodable>(
        _ call: LinkCall, _ type: Req.Type, _ body: (Req) async -> Bool
    ) async throws -> LinkReply {
        try DeviceLinkCodec.ack(call, await body(DeviceLinkCodec.decode(type, from: call)), unavailable: unavailable)
    }

    private static func bool(
        _ call: LinkCall, _ body: (RemoteChatSessionRequest) async -> Bool
    ) async throws -> LinkReply {
        let ok = await body(try DeviceLinkCodec.decode(RemoteChatSessionRequest.self, from: call))
        return LinkReply(
            callID: call.callID, ok: ok, payload: try DeviceLinkCodec.encode(ok), errorMessage: ok ? nil : unavailable)
    }
}

/// Lets a linked device sync with this one, as its `PeerSyncEngine` allows.
public final class SyncLinkCapability: LinkCapability {
    public let id = "sync"
    private let engine: PeerSyncEngine

    public init(engine: PeerSyncEngine) { self.engine = engine }
    public func minimumScope(for method: String) -> DeviceLinkScope { .tabsOnly }

    public func serve(_ call: LinkCall, peer: PeerContext) async throws -> LinkReply {
        switch call.method {
        case "manifest":
            let request =
                call.payload.isEmpty
                ? PeerSyncManifestRequest() : try DeviceLinkCodec.decode(PeerSyncManifestRequest.self, from: call)
            return try DeviceLinkCodec.reply(call, try await engine.serveManifest(request, for: peer))
        case "pull":
            let req = try DeviceLinkCodec.decode(PeerSyncPullRequest.self, from: call)
            return try DeviceLinkCodec.reply(call, try await engine.servePull(req, for: peer))
        case "stop":
            await engine.serveStop(for: peer)
            return LinkReply(callID: call.callID)
        case "push":
            let req = try DeviceLinkCodec.decode(PeerSyncPushRequest.self, from: call)
            return try DeviceLinkCodec.reply(call, try await engine.servePush(req, for: peer))
        default: return .failure(callID: call.callID, message: "Unknown sync method '\(call.method)'")
        }
    }
}

/// Remote Approval capability letting a paired iPhone (with Face ID) or Mac approve/deny commit gates and answer
/// an agent's questions.
/// Requires `.approve` scope.
public final class ApprovalsLinkCapability: LinkCapability, @unchecked Sendable {
    public let id = "approvals"
    private let onDecision: @Sendable (RemoteApprovalDecisionRequest, PeerContext) async -> Bool
    private let onAnswer: @Sendable (RemoteQuestionAnswerRequest) async -> Bool

    public init(
        onDecision: @escaping @Sendable (RemoteApprovalDecisionRequest, PeerContext) async -> Bool,
        onAnswer: @escaping @Sendable (RemoteQuestionAnswerRequest) async -> Bool = { _ in false }
    ) {
        (self.onDecision, self.onAnswer) = (onDecision, onAnswer)
    }
    public func minimumScope(for method: String) -> DeviceLinkScope { .approve }

    public func serve(_ call: LinkCall, peer: PeerContext) async throws -> LinkReply {
        switch call.method {
        case "respond":
            let ok = await onDecision(try DeviceLinkCodec.decode(RemoteApprovalDecisionRequest.self, from: call), peer)
            return LinkReply(callID: call.callID, ok: ok, errorMessage: ok ? nil : "Approval no longer pending")
        case "answer":
            let ok = await onAnswer(try DeviceLinkCodec.decode(RemoteQuestionAnswerRequest.self, from: call))
            return LinkReply(callID: call.callID, ok: ok, errorMessage: ok ? nil : "Question no longer pending")
        default: return .failure(callID: call.callID, message: "Unknown approvals method '\(call.method)'")
        }
    }
}

/// Tracks pending remote tool approvals synchronously inside one owning actor.
public final class RemoteApprovalLedger {
    // MARK: - Types
    private struct Entry {
        let sessionID: UUID
        let turnID: UUID
        let messageID: UUID
        let continuation: CheckedContinuation<Bool, Never>
        var timeoutTask: Task<Void, Never>?
    }
    // MARK: - Variables
    public let timeout: Duration
    private var entries: [UUID: Entry] = [:]
    // MARK: - Initializers
    public init(timeout: Duration = .seconds(180)) { self.timeout = timeout }
    // MARK: - Actions
    public func register(
        approvalID: UUID, sessionID: UUID, turnID: UUID, messageID: UUID,
        continuation: CheckedContinuation<Bool, Never>, onTimeout: @escaping @Sendable (UUID) async -> Void
    ) {
        if let displaced = entries.removeValue(forKey: approvalID) { finish(displaced, returning: false) }
        let timeoutDuration = timeout
        let timeoutTask = Task {
            do { try await Task.sleep(for: timeoutDuration) } catch { return }
            guard !Task.isCancelled else { return }
            await onTimeout(approvalID)
        }
        entries[approvalID] = Entry(
            sessionID: sessionID, turnID: turnID, messageID: messageID,
            continuation: continuation, timeoutTask: timeoutTask)
    }
    public func isPending(_ approvalID: UUID) -> Bool { entries[approvalID] != nil }
    public func resolve(
        approvalID: UUID, approved: Bool, isTurnActive: (UUID, UUID) -> Bool = { _, _ in true }
    ) -> (answered: Bool, sessionID: UUID, messageID: UUID)? {
        guard let entry = entries.removeValue(forKey: approvalID) else { return nil }
        let active = isTurnActive(entry.sessionID, entry.turnID)
        finish(entry, returning: active ? approved : false)
        return (active, entry.sessionID, entry.messageID)
    }
    public func cancel(approvalID: UUID) -> (sessionID: UUID, messageID: UUID)? {
        guard let entry = entries.removeValue(forKey: approvalID) else { return nil }
        finish(entry, returning: false)
        return (entry.sessionID, entry.messageID)
    }
    public func denyAll(sessionID: UUID, turnID: UUID?) -> [(approvalID: UUID, sessionID: UUID, messageID: UUID)] {
        guard !entries.isEmpty else { return [] }
        let cleared = entries.compactMap { id, entry -> (approvalID: UUID, sessionID: UUID, messageID: UUID)? in
            entry.sessionID == sessionID && (turnID == nil || entry.turnID == turnID)
                ? (id, entry.sessionID, entry.messageID) : nil
        }
        for item in cleared {
            if let entry = entries.removeValue(forKey: item.approvalID) { finish(entry, returning: false) }
        }
        return cleared
    }
    private func finish(_ entry: Entry, returning value: Bool) {
        entry.timeoutTask?.cancel()
        entry.continuation.resume(returning: value)
    }
}

// MARK: - Opt-In Mac Host Server (Zero Sockets Unless Hosting Is Explicitly Enabled)

public actor DeviceLinkHostServer {
    // MARK: - Static Variables

    private static let maxPendingHandshakes = 8
    private static let handshakeTimeout: Duration = .seconds(10)
    private static let broadcastTimeout: Duration = .seconds(5)
    private static let lifecycleEventCapability = "__session_lifecycle__"

    // MARK: - Types

    private struct ActivePeerSession {
        let sessionID: UUID
        let peerID: UUID
        let fingerprint: String
        let session: LinkSession
    }
    private struct AuthorizingLinkCapability: LinkCapability {
        let inner: any LinkCapability
        let authorize: @Sendable (DeviceLinkScope) async -> Result<PeerContext, DeviceLinkError>
        var id: String { inner.id }
        func minimumScope(for method: String) -> DeviceLinkScope { inner.minimumScope(for: method) }
        func serve(_ call: LinkCall, peer: PeerContext) async throws -> LinkReply {
            switch await authorize(inner.minimumScope(for: call.method)) {
            case .failure(let error): .failure(callID: call.callID, message: error.localizedDescription)
            case .success(let livePeer): try await inner.serve(call, peer: livePeer)
            }
        }
    }

    // MARK: - Variables

    public let identity: DeviceIdentity
    private let transport: any LinkListenerTransport
    private let onConnectionsChange: (@Sendable (Set<UUID>) async -> Void)?
    private let lookupPeer: @Sendable (String) async -> LinkedDevice?
    private let onPeerPaired: @Sendable (LinkedDevice) async -> Void
    private let onPeerLeft: (@Sendable (UUID) async -> Void)?
    private let onTakeoverRevoked: (@Sendable (String, UUID, UUID) async -> Void)?
    private let onSessionEnded: (@Sendable (_ fingerprint: String, _ sessionID: UUID, _ peerID: UUID) async -> Void)?
    private let onLinkRequest: (@Sendable (UUID, DeviceLinkRequest?) async -> Void)?
    private var capabilities: [any LinkCapability] = []
    private var activeSessions: [String: ActivePeerSession] = [:] {
        didSet {
            guard let onConnectionsChange else { return }
            let connected = connectedPeers
            guard connected != Set(oldValue.values.map(\.peerID)) else { return }
            Task { await onConnectionsChange(connected) }
        }
    }
    private var pendingHandshakes: [UUID: Task<Void, Never>] = [:]
    private var activePairing: ActivePairingCeremony?
    private var activePairingID: UUID?
    private var desk = LinkRequestDesk()
    private var asking: (id: UUID, channel: SecureChannel, scope: DeviceLinkScope, linked: LinkedDevice?)?
    private var listenerTask: Task<Void, Never>?
    private var listenerTaskID: UUID?
    private var hostingGeneration: UInt64 = 0
    private var authorizationGeneration: UInt64 = 0
    public var isHosting: Bool { listenerTask != nil }
    public var listeningPort: UInt16? { transport.listeningPort }
    public var connectedPeerCount: Int { activeSessions.count }
    public var connectedPeers: Set<UUID> { Set(activeSessions.values.map(\.peerID)) }

    // MARK: - Initializers

    public init(
        identity: DeviceIdentity, transport: any LinkListenerTransport,
        lookupPeer: @escaping @Sendable (String) async -> LinkedDevice?,
        onPeerPaired: @escaping @Sendable (LinkedDevice) async -> Void,
        onPeerLeft: (@Sendable (UUID) async -> Void)? = nil,
        onTakeoverRevoked: (@Sendable (String, UUID, UUID) async -> Void)? = nil,
        onSessionEnded: (@Sendable (_ fingerprint: String, _ sessionID: UUID, _ peerID: UUID) async -> Void)? = nil,
        onLinkRequest: (@Sendable (UUID, DeviceLinkRequest?) async -> Void)? = nil,
        onConnectionsChange: (@Sendable (Set<UUID>) async -> Void)? = nil
    ) {
        (self.identity, self.transport, self.lookupPeer, self.onPeerPaired) = (
            identity, transport, lookupPeer, onPeerPaired
        )
        self.onTakeoverRevoked = onTakeoverRevoked ?? onSessionEnded
        (self.onPeerLeft, self.onSessionEnded, self.onLinkRequest, self.onConnectionsChange) = (
            onPeerLeft, onSessionEnded, onLinkRequest, onConnectionsChange
        )
    }

    // MARK: - Actions - Lifecycle

    public func waitUntilListeningPortReady(timeout: Duration = .seconds(2)) async -> UInt16? {
        await transport.waitUntilListeningPortReady(timeout: timeout)
    }

    public func broadcastSyncChanged() async {
        await broadcastEvent(
            LinkStreamEvent(capability: "sync", sessionID: identity.deviceID, kind: "sync.changed"),
            requiredScope: .tabsOnly)
    }

    /// Has connected devices read this host's list of chats again.
    public func broadcastChatsChanged() async {
        await broadcastEvent(
            LinkStreamEvent(
                capability: RemoteAgentStreamEvent.capabilityID, sessionID: identity.deviceID,
                kind: RemoteAgentStreamEvent.chatsChangedKind),
            requiredScope: .tabsOnly)
    }

    public func register(_ capability: any LinkCapability) { capabilities.append(capability) }

    public func startPairingCeremony(
        routes: [LinkRoute], grantedScope: DeviceLinkScope = .approve
    ) -> DeviceInvitePayload {
        let ceremony = ActivePairingCeremony(identity: identity, routes: routes, grantedScope: grantedScope)
        (activePairing, activePairingID) = (ceremony, UUID())
        return ceremony.invite
    }

    public func startHosting() {
        guard listenerTask == nil else { return }
        hostingGeneration &+= 1
        desk = LinkRequestDesk()
        let stream = transport.listen(
            serviceName: identity.name, deviceKind: identity.kind, fingerprintPrefix: identity.shortFingerprint)
        let id = UUID()
        listenerTaskID = id
        listenerTask = Task { [weak self] in
            do {
                for try await pipe in stream {
                    guard let self else { return await pipe.close() }
                    await self.enqueueIncoming(pipe: pipe)
                }
            } catch {}
            await self?.clearListenerTask(id: id)
        }
    }

    public func stopHosting() async {
        hostingGeneration &+= 1
        listenerTask?.cancel()
        (listenerTaskID, listenerTask) = (nil, nil)
        let asked = asking?.id
        for task in pendingHandshakes.values { task.cancel() }
        pendingHandshakes.removeAll()
        await transport.stopListening()
        if let asked { await closeLinkRequest(asked, .canceled) }
        let sessions = activeSessions
        activeSessions.removeAll()
        for entry in sessions.values { await entry.session.close() }
    }

    public func revokePeer(id: UUID) async {
        authorizationGeneration &+= 1
        for entry in activeSessions.values where entry.peerID == id {
            await revokeSession(fingerprint: entry.fingerprint, sessionID: entry.sessionID, notify: true)
        }
    }

    public func revokePeer(fingerprint: String) async {
        authorizationGeneration &+= 1
        if let entry = activeSessions[fingerprint] {
            await revokeSession(fingerprint: entry.fingerprint, sessionID: entry.sessionID, notify: true)
        }
    }

    public func updatePeerScope(id: UUID, scope: DeviceLinkScope) async {
        authorizationGeneration &+= 1
        for entry in activeSessions.values where entry.peerID == id {
            await entry.session.updateScope(scope)
            if scope < .approve { await onSessionEnded?(entry.fingerprint, entry.sessionID, entry.peerID) }
        }
    }

    /// Bumps authorization generation when a peer's remote takeover permission changes.
    public func updatePeerTakeoverPermission(id: UUID, allowed: Bool) async {
        authorizationGeneration &+= 1
        guard !allowed else { return }
        for entry in activeSessions.values where entry.peerID == id {
            await onTakeoverRevoked?(entry.fingerprint, entry.sessionID, entry.peerID)
        }
    }

    public func isSessionCurrent(fingerprint: String, sessionID: UUID) -> Bool {
        activeSessions[fingerprint]?.sessionID == sessionID
    }

    public enum UnicastPermission: Sendable {
        case scopeOnly, takeover, screenShare

        func allows(_ event: LinkStreamEvent, for peer: LinkedDevice) -> Bool {
            if event.capability == ScreenShareWire.capabilityID {
                guard peer.grantedScope >= .approve, event.kind == ScreenShareWire.endedKind,
                    case .ended = ScreenShareWire.decode(event)
                else { return false }
                return true
            }
            if event.capability == TakeoverWire.capabilityID && event.kind == TakeoverWire.frameKind {
                return false
            }
            switch self {
            case .scopeOnly: return true
            case .takeover: return peer.allowsRemoteTakeover
            case .screenShare: return false
            }
        }
    }

    /// Compatibility for existing Live Page and notification senders.
    @discardableResult
    public func emitUnicastEvent(
        _ event: LinkStreamEvent, toPeerFingerprint fingerprint: String, sessionID: UUID,
        requiredScope: DeviceLinkScope = .approve, requiresRemoteTakeover: Bool = true
    ) async -> Bool {
        await emitUnicastEvent(
            event, toPeerFingerprint: fingerprint, sessionID: sessionID,
            requiredScope: requiredScope, permission: requiresRemoteTakeover ? .takeover : .scopeOnly)
    }

    @discardableResult
    public func emitUnicastEvent(
        _ event: LinkStreamEvent, toPeerFingerprint fingerprint: String, sessionID: UUID,
        requiredScope: DeviceLinkScope = .approve, permission: UnicastPermission
    ) async -> Bool {
        guard
            let (current, peer) = await revalidateSession(
                fingerprint: fingerprint, sessionID: sessionID, notifyOnRevoke: true),
            !Task.isCancelled, requiredScope <= peer.grantedScope, permission.allows(event, for: peer)
        else { return false }
        return await Self.deliver(
            event, session: current.session, requiredScope: requiredScope, timeout: Self.broadcastTimeout
        ) { [weak self] in await self?.closeSessionIfCurrent(fingerprint: fingerprint, sessionID: sessionID) }
    }

    /// Re-reads every connected device's persisted record (e.g., when another process updated it).
    public func refreshPeers() async {
        authorizationGeneration &+= 1
        for entry in activeSessions.values {
            _ = await revalidateSession(fingerprint: entry.fingerprint, sessionID: entry.sessionID)
        }
    }

    /// Pushes a streaming event to all connected peers whose live record authorizes `requiredScope`.
    public func broadcastEvent(_ event: LinkStreamEvent, requiredScope: DeviceLinkScope = .approve) async {
        guard !activeSessions.isEmpty, event.capability != ScreenShareWire.capabilityID,
            event.capability != TakeoverWire.capabilityID
        else { return }
        var authorized: [ActivePeerSession] = []
        authorized.reserveCapacity(activeSessions.count)
        for entry in activeSessions.values {
            guard
                let (current, peer) = await revalidateSession(
                    fingerprint: entry.fingerprint, sessionID: entry.sessionID),
                requiredScope <= peer.grantedScope
            else { continue }
            authorized.append(current)
        }
        guard !authorized.isEmpty else { return }
        let timeout = Self.broadcastTimeout
        let send: @Sendable (ActivePeerSession) async -> Void = { [weak self] entry in
            _ = await Self.deliver(event, session: entry.session, requiredScope: requiredScope, timeout: timeout) {
                [weak self] in
                await self?.closeSessionIfCurrent(fingerprint: entry.fingerprint, sessionID: entry.sessionID)
            }
        }
        if authorized.count == 1, let entry = authorized.first { return await send(entry) }
        await withTaskGroup(of: Void.self) { group in
            for entry in authorized { group.addTask { await send(entry) } }
        }
    }

    private func isListening(generation: UInt64) -> Bool {
        !Task.isCancelled && hostingGeneration == generation && listenerTask != nil
    }

    private func clearListenerTask(id: UUID) {
        if listenerTaskID == id { (listenerTaskID, listenerTask) = (nil, nil) }
    }

    private func removeSessionIfCurrent(fingerprint: String, sessionID: UUID) -> ActivePeerSession? {
        activeSessions[fingerprint]?.sessionID == sessionID ? activeSessions.removeValue(forKey: fingerprint) : nil
    }

    private func revokeSession(fingerprint: String, sessionID: UUID, notify: Bool) async {
        guard let removed = removeSessionIfCurrent(fingerprint: fingerprint, sessionID: sessionID) else { return }
        if notify { await onSessionEnded?(removed.fingerprint, removed.sessionID, removed.peerID) }
        await removed.session.revokeAndClose()
    }

    private func revalidateSession(
        fingerprint: String, sessionID: UUID, notifyOnRevoke: Bool = false
    ) async -> (ActivePeerSession, LinkedDevice)? {
        guard activeSessions[fingerprint]?.sessionID == sessionID else { return nil }
        let generation = authorizationGeneration
        guard let peer = await lookupPeer(fingerprint) else {
            await revokeSession(fingerprint: fingerprint, sessionID: sessionID, notify: notifyOnRevoke)
            return nil
        }
        guard let current = activeSessions[fingerprint], current.sessionID == sessionID else { return nil }
        await current.session.updateScope(peer.grantedScope)
        guard activeSessions[fingerprint]?.sessionID == sessionID, current.peerID == peer.id,
            peer.publicKeyFingerprint == fingerprint
        else { return nil }
        // A concurrent permission edit may concern a different peer. Read again before delivering.
        if generation != authorizationGeneration {
            return await revalidateSession(
                fingerprint: fingerprint, sessionID: sessionID, notifyOnRevoke: notifyOnRevoke)
        }
        return (current, peer)
    }

    private func sessionEnded(_ entry: ActivePeerSession) async {
        _ = removeSessionIfCurrent(fingerprint: entry.fingerprint, sessionID: entry.sessionID)
        await onSessionEnded?(entry.fingerprint, entry.sessionID, entry.peerID)
        if activeSessions[entry.fingerprint] == nil { await onPeerLeft?(entry.peerID) }
    }

    private func closeSessionIfCurrent(fingerprint: String, sessionID: UUID) async {
        if let removed = removeSessionIfCurrent(fingerprint: fingerprint, sessionID: sessionID) {
            await removed.session.close()
        }
    }

    private func authorizeCall(
        fingerprint: String, sessionID: UUID, required: DeviceLinkScope
    ) async -> Result<PeerContext, DeviceLinkError> {
        guard let (_, existing) = await revalidateSession(fingerprint: fingerprint, sessionID: sessionID) else {
            return .failure(.peerRevoked)
        }
        guard required <= existing.grantedScope else {
            return .failure(.unauthorizedScope(required: required, granted: existing.grantedScope))
        }
        return .success(
            PeerContext(
                peerID: existing.id, peerName: existing.name, peerKind: existing.kind,
                publicKeyFingerprint: fingerprint, effectiveScope: existing.grantedScope,
                sessionID: sessionID, allowsRemoteTakeover: existing.allowsRemoteTakeover,
                allowsScreenSharing: existing.allowsScreenSharing,
                allowsScreenControl: existing.allowsScreenControl))
    }

    private func enqueueIncoming(pipe: any LinkPipe) async {
        guard pendingHandshakes.count < Self.maxPendingHandshakes else { return await pipe.close() }
        let handshakeID = UUID()
        pendingHandshakes[handshakeID] = Task { [weak self] in
            guard let self else { return await pipe.close() }
            await self.acceptIncoming(pipe: pipe, handshakeID: handshakeID)
        }
    }

    private func acceptIncoming(pipe: any LinkPipe, handshakeID: UUID) async {
        defer { pendingHandshakes.removeValue(forKey: handshakeID) }
        let expectedGeneration = hostingGeneration
        let activeInvite = activePairing?.invite.isExpired() == false ? activePairing?.invite : nil
        let pairingSecret = activeInvite?.preSharedSecretData
        let pairingID = activeInvite == nil ? nil : activePairingID
        let lookupPeerFn = lookupPeer
        do {
            // Empty PSK lets already-paired peers reconnect even while a pairing invite is active.
            let channel = try await SecureChannel.establish(
                over: pipe, localIdentity: identity, isInitiator: false, preSharedSecret: pairingSecret,
                timeout: Self.handshakeTimeout,
                resolvePSK: { await lookupPeerFn($0) != nil ? Data() : (pairingSecret ?? Data()) })
            guard isListening(generation: expectedGeneration) else { return await channel.close() }

            let peer = channel.peer
            let grantedScope: DeviceLinkScope
            if channel.asksToLink {
                guard let linked = await askPerson(about: channel) else { return }
                grantedScope = linked.grantedScope
            } else if let existing = await lookupPeer(peer.fingerprint) {
                grantedScope = existing.grantedScope
            } else if channel.usesSecret, let pairingID, activePairingID == pairingID,
                activePairing?.invite.isExpired() == false, isListening(generation: expectedGeneration)
            {
                // Consume the single-use invite before suspending on persistence.
                let defaultScope = activePairing?.grantedScope ?? .approve
                (activePairing, activePairingID) = (nil, nil)
                await onPeerPaired(Self.makeLinkedDevice(from: peer, scope: defaultScope))
                grantedScope = defaultScope
            } else {
                return await channel.close()
            }
            guard isListening(generation: expectedGeneration) else { return await channel.close() }

            let (sessionID, session) = (UUID(), LinkSession(channel: channel, grantedScope: grantedScope))
            for cap in capabilities {
                await session.register(
                    AuthorizingLinkCapability(inner: cap) { [weak self] required in
                        guard let self else { return .failure(.peerRevoked) }
                        return await self.authorizeCall(
                            fingerprint: peer.fingerprint, sessionID: sessionID, required: required)
                    })
            }
            let watchStream = await session.subscribeEvents(capability: Self.lifecycleEventCapability)

            // Re-verify persisted pairing and scope; concurrent revokes/scope edits bump authorizationGeneration.
            let expectedAuthGeneration = authorizationGeneration
            let recheckedPeer = await lookupPeer(peer.fingerprint)
            if let currentPeer = recheckedPeer { await session.updateScope(currentPeer.grantedScope) }
            guard isListening(generation: expectedGeneration), authorizationGeneration == expectedAuthGeneration,
                let currentPeer = recheckedPeer
            else { return await session.close() }

            let entry = ActivePeerSession(
                sessionID: sessionID, peerID: currentPeer.id, fingerprint: peer.fingerprint, session: session)
            // Atomically install before awaiting displaced teardown.
            let displaced = activeSessions.updateValue(entry, forKey: peer.fingerprint)
            Task { [weak self] in
                for await _ in watchStream {}
                await self?.sessionEnded(entry)
            }
            await session.start()
            if let displaced {
                await onSessionEnded?(displaced.fingerprint, displaced.sessionID, displaced.peerID)
                await displaced.session.close()
            }
        } catch {
            await pipe.close()
        }
    }

    // MARK: - Actions - Requests to Link

    public func answerLinkRequest(_ id: UUID, connects: Bool) async {
        guard let asking, asking.id == id, asking.linked == nil else { return }
        guard connects else {
            desk.close(id, canceled: true)
            return await closeLinkRequest(id, .canceled)
        }
        do { try await agree(.person, to: id) } catch { await closeLinkRequest(id) }
    }

    private func askPerson(about channel: SecureChannel) async -> LinkedDevice? {
        let (id, peer) = (UUID(), channel.peer)
        guard let onLinkRequest else { return await refuse(channel, .inviteOnly) }
        let scope = await lookupPeer(peer.fingerprint)?.grantedScope ?? .approve
        if let refusal = desk.open(id, for: peer.fingerprint) { return await refuse(channel, refusal) }
        asking = (id, channel, scope, nil)
        let expiresAt = Date().addingTimeInterval(LinkRequestDesk.lifetime)
        let expiry = Task { [weak self] in
            try await Task.sleep(for: .seconds(LinkRequestDesk.lifetime))
            await self?.closeLinkRequest(id, .expired)
        }
        defer { expiry.cancel() }
        do {
            let number = try await channel.takeLinkRequest()
            guard asking?.id == id else { return nil }
            desk.ask()
            await onLinkRequest(
                id,
                DeviceLinkRequest(
                    id: id, deviceName: peer.displayName, deviceKind: peer.kind, scope: scope, number: number,
                    expiresAt: expiresAt))
            guard asking?.id == id else {
                await onLinkRequest(id, nil)
                return nil
            }
            guard case .confirmed = try await channel.receiveLinkMessage() else { throw LinkRefusal.canceled }
            try await agree(.device, to: id)
            guard case .ready = try await channel.receiveLinkMessage(), let linked = asking?.linked, asking?.id == id
            else { throw LinkRefusal.canceled }
            asking = nil
            desk.close(id)
            return linked
        } catch {
            await closeLinkRequest(id)
            return nil
        }
    }

    private func agree(_ party: LinkRequestDesk.Party, to id: UUID) async throws {
        guard desk.agree(id, party) else { return }
        await onLinkRequest?(id, nil)
        guard let asked = asking, asked.id == id else { return }
        let device = Self.makeLinkedDevice(from: asked.channel.peer, scope: asked.scope)
        asking?.linked = device
        await onPeerPaired(device)
        guard await lookupPeer(asked.channel.peer.fingerprint) != nil else { throw DeviceLinkError.transportClosed }
        try await asked.channel.send(.link(.linked))
    }

    private func refuse(_ channel: SecureChannel, _ refusal: LinkRefusal) async -> LinkedDevice? {
        try? await channel.send(.link(.refused(refusal)))
        await channel.close()
        return nil
    }

    private func closeLinkRequest(_ id: UUID, _ refusal: LinkRefusal? = nil) async {
        guard let asked = asking, asked.id == id else { return }
        asking = nil
        desk.close(id)
        await onLinkRequest?(id, nil)
        if let refusal, asked.linked == nil { try? await asked.channel.send(.link(.refused(refusal))) }
        await asked.channel.close()
    }

    private static func makeLinkedDevice(from peer: AuthenticatedPeer, scope: DeviceLinkScope) -> LinkedDevice {
        LinkedDevice(
            id: peer.deviceID, name: peer.displayName, kind: peer.kind, publicKeyFingerprint: peer.fingerprint,
            publicKeyData: peer.publicKeyData, grantedScope: scope, routes: [])
    }

    private nonisolated static func deliver(
        _ event: LinkStreamEvent, session: LinkSession, requiredScope: DeviceLinkScope,
        timeout: Duration, onTimeout: @escaping @Sendable () async -> Void
    ) async -> Bool {
        let state = Mutex(false)
        let markDone: @Sendable () -> Void = { state.withLock { $0 = true } }
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                do {
                    try await session.emit(event: event, requiredScope: requiredScope)
                    markDone()
                    return true
                } catch DeviceLinkError.frameTooLarge {
                    markDone()
                    return false
                } catch {
                    markDone()
                    await onTimeout()
                    return false
                }
            }
            group.addTask {
                do { try await Task.sleep(for: timeout) } catch { return false }
                let timedOut = state.withLock { finished in
                    defer { finished = true }
                    return !finished
                }
                if timedOut { await onTimeout() }
                return false
            }
            let result = await group.next() ?? false
            group.cancelAll()
            return result
        }
    }
}
