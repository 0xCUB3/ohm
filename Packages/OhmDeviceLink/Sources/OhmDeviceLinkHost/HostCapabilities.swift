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

    public func minimumScope(for method: String) -> DeviceLinkScope {
        .tabsOnly
    }

    public func serve(_ call: LinkCall, peer: PeerContext) async throws -> LinkReply {
        switch call.method {
        case "list":
            return try DeviceLinkCodec.reply(call, await fetchShareableTabs())
        case "send":
            let req = try DeviceLinkCodec.decode(SendTabRequest.self, from: call)
            let ok = await onReceiveSharedTab(req, peer)
            return LinkReply(callID: call.callID, ok: ok, errorMessage: ok ? nil : "Rejected non-web URL")
        default:
            return .failure(callID: call.callID, message: "Unknown tabs method '\(call.method)'")
        }
    }
}

/// Agent Relay capability routing remote Ask chats into the Mac's native Ask/Harness execution path.
/// Listing and reading chats needs `.tabsOnly`; chatting, steering, stopping and Ask's settings need `.approve`
/// (the Mac's permission mode holds what its agents then do, whoever asked); one-shot `run` keeps requiring `.fullControl`.
public final class AgentRelayCapability: LinkCapability, @unchecked Sendable {
    public let id = "agents"
    private let onRunRemoteAsk: @Sendable (RemoteAskRequest, PeerContext) async -> RemoteAskResponse
    private let onListChatSessions: @Sendable () async -> RemoteChatList
    private let onFetchChatSession: @Sendable (UUID) async -> RemoteChatSessionDetail?
    private let onFetchStepWork: @Sendable (RemoteStepWorkRequest) async -> AgentStepWork?
    private let onFetchFile: @Sendable (ChatFileRequest) async -> ChatFilePiece?
    private let onSendChatMessage: @Sendable (RemoteChatSendRequest, PeerContext) async -> RemoteChatSessionDetail?
    private let onStopChatSession: @Sendable (UUID, String?, PeerContext) async -> Bool
    private let onRevokeLease: @Sendable (UUID, PeerContext) async -> Bool
    private let onRestoreLease: @Sendable (UUID, PeerContext) async -> Bool
    private let onChangeChat: @Sendable (UUID, ChatChange) async -> Bool
    private let onChangeFolder: @Sendable (String, ChatFolderSettings) async -> Bool
    private let onBrowseFolders: @Sendable (FolderBrowseRequest) async -> FolderListing?
    private let onMoveChat: @Sendable (ChatMoveRequest, PeerContext) async -> ChatMoveAnswer?
    private let onTakePiece: @Sendable (ChatMovePiece) async -> Bool
    private let onTakeChat: @Sendable (ChatMoveArrival) async -> ChatMoveAnswer?
    private let onHearRoutes: @Sendable ([LinkRoute], PeerContext) async -> Void
    private let onProvideRoutes: @Sendable () async -> [LinkRoute]
    private let onViewChat: @Sendable (UUID?, PeerContext) async -> Void
    private let onFetchProviderSettings: @Sendable (Bool) async -> RemoteProviderSettingsSnapshot?
    private let onUpdateProviderSettings:
        @Sendable (RemoteProviderSettingsPatch, PeerContext) async -> RemoteProviderSettingsSnapshot?
    private let onWriteTitle: @Sendable (ChatTitleRequest) async -> String?
    private let onRequestAskAccess: @Sendable (PeerContext) async -> RemoteAccessUpgradeResponse

    public init(
        onListChatSessions: @escaping @Sendable () async -> RemoteChatList = { RemoteChatList([]) },
        onFetchChatSession: @escaping @Sendable (UUID) async -> RemoteChatSessionDetail? = { _ in nil },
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
        onViewChat: @escaping @Sendable (UUID?, PeerContext) async -> Void = { _, _ in },
        onFetchProviderSettings: @escaping @Sendable (Bool) async -> RemoteProviderSettingsSnapshot? = { _ in nil },
        onUpdateProviderSettings:
            @escaping @Sendable (RemoteProviderSettingsPatch, PeerContext) async -> RemoteProviderSettingsSnapshot? = {
                _, _ in nil
            },
        onWriteTitle: @escaping @Sendable (ChatTitleRequest) async -> String? = { _ in nil },
        onRequestAskAccess: @escaping @Sendable (PeerContext) async -> RemoteAccessUpgradeResponse = { peer in
            RemoteAccessUpgradeResponse(
                approved: peer.effectiveScope >= .approve,
                grantedScope: peer.effectiveScope,
                message: peer.effectiveScope >= .approve
                    ? nil : "Ask access requests aren’t supported on this host."
            )
        },
        onRunRemoteAsk: @escaping @Sendable (RemoteAskRequest, PeerContext) async -> RemoteAskResponse
    ) {
        self.onRunRemoteAsk = onRunRemoteAsk
        self.onListChatSessions = onListChatSessions
        self.onFetchChatSession = onFetchChatSession
        self.onFetchStepWork = onFetchStepWork
        self.onFetchFile = onFetchFile
        self.onSendChatMessage = onSendChatMessage
        self.onStopChatSession = onStopChatSession
        self.onRevokeLease = onRevokeLease
        self.onRestoreLease = onRestoreLease
        self.onChangeChat = onChangeChat
        self.onChangeFolder = onChangeFolder
        self.onBrowseFolders = onBrowseFolders
        self.onMoveChat = onMoveChat
        self.onTakePiece = onTakePiece
        self.onTakeChat = onTakeChat
        self.onHearRoutes = onHearRoutes
        self.onProvideRoutes = onProvideRoutes
        self.onViewChat = onViewChat
        self.onFetchProviderSettings = onFetchProviderSettings
        self.onUpdateProviderSettings = onUpdateProviderSettings
        self.onWriteTitle = onWriteTitle
        self.onRequestAskAccess = onRequestAskAccess
    }

    public func minimumScope(for method: String) -> DeviceLinkScope {
        switch method {
        case "list", "sessions", "session", "work", "file", "settings", "requestAccess", "view", "routes":
            return .tabsOnly
        case "send", "stop", "revokeLease", "restoreLease", "change", "changeFolder", "browseFolders", "moveChat",
            "movePiece", "takeChat", "updateSettings", "title":
            return .approve
        default: return .fullControl
        }
    }

    public func serve(_ call: LinkCall, peer: PeerContext) async throws -> LinkReply {
        switch call.method {
        case "run":
            let response = await onRunRemoteAsk(try Self.decode(RemoteAskRequest.self, from: call), peer)
            return LinkReply(callID: call.callID, ok: response.accepted, payload: try DeviceLinkCodec.encode(response))
        case "sessions":
            return try Self.reply(call, await onListChatSessions())
        case "session":
            let req = try Self.decode(RemoteChatSessionRequest.self, from: call)
            return try Self.optionalReply(call, await onFetchChatSession(req.sessionID))
        case "work":
            return try Self.optionalReply(
                call, await onFetchStepWork(try Self.decode(RemoteStepWorkRequest.self, from: call)))
        case "file":
            return try Self.optionalReply(call, await onFetchFile(try Self.decode(ChatFileRequest.self, from: call)))
        case "send":
            return try Self.optionalReply(
                call, await onSendChatMessage(try Self.decode(RemoteChatSendRequest.self, from: call), peer))
        case "stop":
            let req = try Self.decode(RemoteChatSessionRequest.self, from: call)
            let ok = await onStopChatSession(req.sessionID, req.turnID, peer)
            return LinkReply(
                callID: call.callID, ok: ok, payload: try DeviceLinkCodec.encode(ok),
                errorMessage: ok ? nil : Self.unavailable)
        case "revokeLease":
            let req = try Self.decode(RemoteChatSessionRequest.self, from: call)
            let ok = await onRevokeLease(req.sessionID, peer)
            return LinkReply(
                callID: call.callID, ok: ok, payload: try DeviceLinkCodec.encode(ok),
                errorMessage: ok ? nil : Self.unavailable)
        case "restoreLease":
            let req = try Self.decode(RemoteChatSessionRequest.self, from: call)
            let ok = await onRestoreLease(req.sessionID, peer)
            return LinkReply(
                callID: call.callID, ok: ok, payload: try DeviceLinkCodec.encode(ok),
                errorMessage: ok ? nil : Self.unavailable)
        case "change":
            let req = try Self.decode(RemoteChatChangeRequest.self, from: call)
            return Self.ack(call, await onChangeChat(req.sessionID, req.change))
        case "changeFolder":
            let req = try Self.decode(RemoteFolderChangeRequest.self, from: call)
            return Self.ack(call, await onChangeFolder(req.path, req.settings))
        case "browseFolders":
            return try Self.optionalReply(
                call, await onBrowseFolders(try Self.decode(FolderBrowseRequest.self, from: call)))
        case "moveChat":
            return try Self.optionalReply(
                call, await onMoveChat(try Self.decode(ChatMoveRequest.self, from: call), peer))
        case "movePiece":
            return Self.ack(call, await onTakePiece(try Self.decode(ChatMovePiece.self, from: call)))
        case "takeChat":
            return try Self.optionalReply(call, await onTakeChat(try Self.decode(ChatMoveArrival.self, from: call)))
        case "routes":
            let routes = try Self.decode([LinkRoute].self, from: call)
            let safe = Array(routes.filter(\.staysInOwnNetworks).prefix(8))
            if !safe.isEmpty {
                await onHearRoutes(safe, peer)
            }
            let own = Array((await onProvideRoutes()).filter(\.staysInOwnNetworks).prefix(8))
            return try Self.reply(call, own)
        case "view":
            await onViewChat(try Self.decode(UUID?.self, from: call), peer)
            return LinkReply(callID: call.callID)
        case "settings":
            let req =
                (try? Self.decode(RemoteProviderSettingsRequest.self, from: call)) ?? RemoteProviderSettingsRequest()
            let snapshot = await onFetchProviderSettings(req.forceRefresh)?.redactedForRemote()
            return try Self.optionalReply(call, snapshot, unavailable: Self.settingsUnavailable)
        case "updateSettings":
            let patch = try Self.decode(RemoteProviderSettingsPatch.self, from: call)
            let localOnlyFields = patch.localOnlyRemoteFields
            guard localOnlyFields.isEmpty else {
                return .failure(
                    callID: call.callID,
                    message: "Modifying \(localOnlyFields.joined(separator: ", ")) can only be changed on that Mac.")
            }
            let snapshot = await onUpdateProviderSettings(patch, peer)?.redactedForRemote()
            return try Self.optionalReply(call, snapshot, unavailable: Self.settingsUnavailable)
        case "title":
            return try Self.reply(call, await onWriteTitle(try Self.decode(ChatTitleRequest.self, from: call)))
        case "requestAccess":
            let response =
                peer.effectiveScope >= .approve
                ? RemoteAccessUpgradeResponse(approved: true, grantedScope: peer.effectiveScope)
                : await onRequestAskAccess(peer)
            return try Self.reply(call, response)
        default:
            return .failure(callID: call.callID, message: "Unknown agents method '\(call.method)'")
        }
    }

    private static let unavailable = "Chat unavailable on this Mac"
    private static let settingsUnavailable = "Provider settings unavailable on this Mac"

    private static func decode<T: Decodable>(_ type: T.Type, from call: LinkCall) throws -> T {
        try DeviceLinkCodec.decode(type, from: call)
    }

    private static func reply<T: Encodable>(_ call: LinkCall, _ value: T) throws -> LinkReply {
        try DeviceLinkCodec.reply(call, value)
    }

    private static func optionalReply<T: Encodable>(
        _ call: LinkCall, _ value: T?, unavailable: String = AgentRelayCapability.unavailable
    ) throws -> LinkReply {
        try DeviceLinkCodec.optionalReply(call, value, unavailable: unavailable)
    }

    private static func ack(_ call: LinkCall, _ ok: Bool) -> LinkReply {
        DeviceLinkCodec.ack(call, ok, unavailable: unavailable)
    }
}

/// Lets a linked device sync with this one, as its `PeerSyncEngine` allows.
public final class SyncLinkCapability: LinkCapability {
    public let id = "sync"
    private let engine: PeerSyncEngine

    public init(engine: PeerSyncEngine) {
        self.engine = engine
    }

    public func minimumScope(for method: String) -> DeviceLinkScope {
        .tabsOnly
    }

    public func serve(_ call: LinkCall, peer: PeerContext) async throws -> LinkReply {
        switch call.method {
        case "manifest":
            let request =
                call.payload.isEmpty
                ? PeerSyncManifestRequest()
                : try DeviceLinkCodec.decode(PeerSyncManifestRequest.self, from: call)
            return try DeviceLinkCodec.reply(call, try await engine.serveManifest(request, for: peer))
        case "pull":
            let request = try DeviceLinkCodec.decode(PeerSyncPullRequest.self, from: call)
            return try DeviceLinkCodec.reply(call, try await engine.servePull(request, for: peer))
        case "stop":
            await engine.serveStop(for: peer)
            return LinkReply(callID: call.callID)
        case "push":
            let request = try DeviceLinkCodec.decode(PeerSyncPushRequest.self, from: call)
            return try DeviceLinkCodec.reply(call, try await engine.servePush(request, for: peer))
        default:
            return .failure(callID: call.callID, message: "Unknown sync method '\(call.method)'")
        }
    }
}

/// Remote Approval capability letting a paired iPhone (with Face ID) or Mac approve/deny commit gates.
/// Requires `.approve` scope.
public final class ApprovalsLinkCapability: LinkCapability, @unchecked Sendable {
    public let id = "approvals"
    private let onDecision: @Sendable (RemoteApprovalDecisionRequest, PeerContext) async -> Bool

    public init(onDecision: @escaping @Sendable (RemoteApprovalDecisionRequest, PeerContext) async -> Bool) {
        self.onDecision = onDecision
    }

    public func minimumScope(for method: String) -> DeviceLinkScope {
        .approve
    }

    public func serve(_ call: LinkCall, peer: PeerContext) async throws -> LinkReply {
        switch call.method {
        case "respond":
            let req = try DeviceLinkCodec.decode(RemoteApprovalDecisionRequest.self, from: call)
            let ok = await onDecision(req, peer)
            return LinkReply(callID: call.callID, ok: ok, errorMessage: ok ? nil : "Approval no longer pending")
        default:
            return .failure(callID: call.callID, message: "Unknown approvals method '\(call.method)'")
        }
    }
}

/// Tracks pending remote tool approvals synchronously inside a single owning actor
/// (zero cross-actor suspension windows), guaranteeing every registered continuation
/// resumes exactly once and bounded timeouts fire cleanly.
public final class RemoteApprovalLedger {
    // MARK: - Types

    private struct Entry {
        let id: UUID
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

    public init(timeout: Duration = .seconds(180)) {
        self.timeout = timeout
    }

    // MARK: - Actions

    public func register(
        approvalID: UUID,
        sessionID: UUID,
        turnID: UUID,
        messageID: UUID,
        continuation: CheckedContinuation<Bool, Never>,
        onTimeout: @escaping @Sendable (UUID) async -> Void
    ) {
        if let displaced = entries.removeValue(forKey: approvalID) {
            displaced.timeoutTask?.cancel()
            displaced.continuation.resume(returning: false)
        }
        let timeoutDuration = timeout
        let timeoutTask = Task {
            do {
                try await Task.sleep(for: timeoutDuration)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await onTimeout(approvalID)
        }
        entries[approvalID] = Entry(
            id: approvalID,
            sessionID: sessionID,
            turnID: turnID,
            messageID: messageID,
            continuation: continuation,
            timeoutTask: timeoutTask
        )
    }

    public func isPending(_ approvalID: UUID) -> Bool {
        entries[approvalID] != nil
    }

    public func resolve(
        approvalID: UUID,
        approved: Bool,
        isTurnActive: (UUID, UUID) -> Bool = { _, _ in true }
    ) -> (answered: Bool, sessionID: UUID, messageID: UUID)? {
        guard let entry = entries.removeValue(forKey: approvalID) else {
            return nil
        }
        entry.timeoutTask?.cancel()
        let active = isTurnActive(entry.sessionID, entry.turnID)
        entry.continuation.resume(returning: active ? approved : false)
        return (answered: active, sessionID: entry.sessionID, messageID: entry.messageID)
    }

    public func cancel(approvalID: UUID) -> (sessionID: UUID, messageID: UUID)? {
        guard let entry = entries.removeValue(forKey: approvalID) else {
            return nil
        }
        entry.timeoutTask?.cancel()
        entry.continuation.resume(returning: false)
        return (sessionID: entry.sessionID, messageID: entry.messageID)
    }

    public func denyAll(sessionID: UUID, turnID: UUID?) -> [(approvalID: UUID, sessionID: UUID, messageID: UUID)] {
        let matchingIDs = entries.compactMap { id, entry in
            entry.sessionID == sessionID && (turnID == nil || entry.turnID == turnID) ? id : nil
        }
        var cleared: [(approvalID: UUID, sessionID: UUID, messageID: UUID)] = []
        cleared.reserveCapacity(matchingIDs.count)
        for id in matchingIDs {
            guard let entry = entries.removeValue(forKey: id) else { continue }
            entry.timeoutTask?.cancel()
            entry.continuation.resume(returning: false)
            cleared.append((approvalID: id, sessionID: entry.sessionID, messageID: entry.messageID))
        }
        return cleared
    }
}

// MARK: - Opt-In Mac Host Server (Zero Sockets Unless Hosting Is Explicitly Enabled)

public actor DeviceLinkHostServer {
    private static let maxPendingHandshakes = 8
    private static let handshakeTimeout: Duration = .seconds(10)
    private static let broadcastTimeout: Duration = .seconds(5)
    private static let lifecycleEventCapability = "__session_lifecycle__"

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

        func minimumScope(for method: String) -> DeviceLinkScope {
            inner.minimumScope(for: method)
        }

        func serve(_ call: LinkCall, peer: PeerContext) async throws -> LinkReply {
            let required = inner.minimumScope(for: call.method)
            switch await authorize(required) {
            case .failure(let error):
                return .failure(callID: call.callID, message: error.localizedDescription)
            case .success(let livePeer):
                return try await inner.serve(call, peer: livePeer)
            }
        }
    }

    public let identity: DeviceIdentity
    private let transport: any LinkListenerTransport
    private var capabilities: [any LinkCapability] = []
    private var activeSessions: [String: ActivePeerSession] = [:] {
        didSet {
            let connected = connectedPeers
            guard connected != Set(oldValue.values.map(\.peerID)), let onConnectionsChange else { return }
            Task { await onConnectionsChange(connected) }
        }
    }
    private let onConnectionsChange: (@Sendable (Set<UUID>) async -> Void)?
    private var pendingHandshakes: [UUID: Task<Void, Never>] = [:]
    private var activePairing: ActivePairingCeremony?
    private var activePairingID: UUID?
    private var desk = LinkRequestDesk()
    /// The device this Mac asks about, the access the question names, and the
    /// record it keeps once both screens agreed.
    private var asking: (id: UUID, channel: SecureChannel, scope: DeviceLinkScope, linked: LinkedDevice?)?
    private var listenerTask: Task<Void, Never>?
    private var listenerTaskID: UUID?
    private var hostingGeneration: UInt64 = 0
    private var authorizationGeneration: UInt64 = 0
    private var lookupPeer: @Sendable (String) async -> LinkedDevice?
    private var onPeerPaired: @Sendable (LinkedDevice) async -> Void
    /// Told when a device that was connected no longer is.
    private let onPeerLeft: (@Sendable (UUID) async -> Void)?
    /// Told whenever a specific authenticated session ends, is displaced, or is revoked.
    private let onSessionEnded: (@Sendable (_ fingerprint: String, _ sessionID: UUID, _ peerID: UUID) async -> Void)?
    /// Shows a device's request to link, or, with none, takes the one with that ID off the screen.
    private let onLinkRequest: (@Sendable (UUID, DeviceLinkRequest?) async -> Void)?

    public init(
        identity: DeviceIdentity,
        transport: any LinkListenerTransport,
        lookupPeer: @escaping @Sendable (String) async -> LinkedDevice?,
        onPeerPaired: @escaping @Sendable (LinkedDevice) async -> Void,
        onPeerLeft: (@Sendable (UUID) async -> Void)? = nil,
        onSessionEnded: (@Sendable (_ fingerprint: String, _ sessionID: UUID, _ peerID: UUID) async -> Void)? = nil,
        onLinkRequest: (@Sendable (UUID, DeviceLinkRequest?) async -> Void)? = nil,
        onConnectionsChange: (@Sendable (Set<UUID>) async -> Void)? = nil
    ) {
        self.identity = identity
        self.transport = transport
        self.lookupPeer = lookupPeer
        self.onPeerPaired = onPeerPaired
        self.onPeerLeft = onPeerLeft
        self.onSessionEnded = onSessionEnded
        self.onLinkRequest = onLinkRequest
        self.onConnectionsChange = onConnectionsChange
    }

    public var isHosting: Bool { listenerTask != nil }

    public var listeningPort: UInt16? { transport.listeningPort }

    public func waitUntilListeningPortReady(timeout: Duration = .seconds(2)) async -> UInt16? {
        await transport.waitUntilListeningPortReady(timeout: timeout)
    }

    public func broadcastSyncChanged() async {
        let event = LinkStreamEvent(
            capability: "sync",
            sessionID: identity.deviceID,
            kind: "sync.changed",
            payload: Data()
        )
        await broadcastEvent(event, requiredScope: .tabsOnly)
    }

    /// Has connected devices read this host's list of chats again.
    public func broadcastChatsChanged() async {
        await broadcastEvent(
            LinkStreamEvent(
                capability: RemoteAgentStreamEvent.capabilityID, sessionID: identity.deviceID,
                kind: RemoteAgentStreamEvent.chatsChangedKind),
            requiredScope: .tabsOnly)
    }

    public func register(_ capability: any LinkCapability) {
        capabilities.append(capability)
    }

    public func startPairingCeremony(
        routes: [LinkRoute],
        grantedScope: DeviceLinkScope = .approve
    ) -> DeviceInvitePayload {
        let ceremony = ActivePairingCeremony(
            identity: identity, routes: routes, grantedScope: grantedScope)
        activePairing = ceremony
        activePairingID = UUID()
        return ceremony.invite
    }

    public func startHosting() {
        guard listenerTask == nil else { return }
        hostingGeneration &+= 1
        desk = LinkRequestDesk()
        let stream = transport.listen(
            serviceName: identity.name,
            deviceKind: identity.kind,
            fingerprintPrefix: identity.shortFingerprint
        )
        let id = UUID()
        listenerTaskID = id
        listenerTask = Task { [weak self] in
            do {
                for try await pipe in stream {
                    guard let self else {
                        await pipe.close()
                        return
                    }
                    await self.enqueueIncoming(pipe: pipe)
                }
            } catch {
                // Listener stopped or cancelled cleanly.
            }
            await self?.clearListenerTask(id: id)
        }
    }

    public func stopHosting() async {
        hostingGeneration &+= 1
        listenerTaskID = nil
        listenerTask?.cancel()
        listenerTask = nil
        let asked = asking?.id
        let handshakes = Array(pendingHandshakes.values)
        pendingHandshakes.removeAll()
        for task in handshakes {
            task.cancel()
        }
        await transport.stopListening()
        if let asked { await closeLinkRequest(asked, .canceled) }
        let sessions = Array(activeSessions.values)
        activeSessions.removeAll()
        for entry in sessions {
            await entry.session.close()
        }
    }

    public func revokePeer(id: UUID) async {
        authorizationGeneration &+= 1
        let matching = activeSessions.values.filter { $0.peerID == id }
        for entry in matching {
            if let removed = removeSessionIfCurrent(fingerprint: entry.fingerprint, sessionID: entry.sessionID) {
                await onSessionEnded?(removed.fingerprint, removed.sessionID, removed.peerID)
                await removed.session.revokeAndClose()
            }
        }
    }

    public func revokePeer(fingerprint: String) async {
        authorizationGeneration &+= 1
        if let entry = activeSessions.removeValue(forKey: fingerprint) {
            await onSessionEnded?(entry.fingerprint, entry.sessionID, entry.peerID)
            await entry.session.revokeAndClose()
        }
    }

    public func updatePeerScope(id: UUID, scope: DeviceLinkScope) async {
        authorizationGeneration &+= 1
        let matching = activeSessions.values.filter { $0.peerID == id }
        for entry in matching {
            await entry.session.updateScope(scope)
            if scope < .approve {
                await onSessionEnded?(entry.fingerprint, entry.sessionID, entry.peerID)
            }
        }
    }

    /// Bumps authorization generation when a peer's remote takeover permission changes.
    public func updatePeerTakeoverPermission(id: UUID, allowed: Bool) async {
        authorizationGeneration &+= 1
        if !allowed {
            let matching = activeSessions.values.filter { $0.peerID == id }
            for entry in matching {
                await onSessionEnded?(entry.fingerprint, entry.sessionID, entry.peerID)
            }
        }
    }

    /// Whether `sessionID` is still the active authenticated session for `fingerprint`.
    public func isSessionCurrent(fingerprint: String, sessionID: UUID) -> Bool {
        activeSessions[fingerprint]?.sessionID == sessionID
    }

    /// Strict unicast event emission to ONE authenticated connection session (`fingerprint` + `sessionID`).
    /// Revalidates live pairing, scope, and (when requested) `allowsRemoteTakeover` before sending.
    /// NEVER broadcasts to other peers or replaced sessions.
    @discardableResult
    public func emitUnicastEvent(
        _ event: LinkStreamEvent,
        toPeerFingerprint fingerprint: String,
        sessionID: UUID,
        requiredScope: DeviceLinkScope = .approve,
        requiresRemoteTakeover: Bool = true
    ) async -> Bool {
        guard let entry = activeSessions[fingerprint], entry.sessionID == sessionID else {
            return false
        }
        guard let peer = await lookupPeer(fingerprint) else {
            if let removed = removeSessionIfCurrent(fingerprint: fingerprint, sessionID: sessionID) {
                await onSessionEnded?(removed.fingerprint, removed.sessionID, removed.peerID)
                await removed.session.revokeAndClose()
            }
            return false
        }
        guard let current = activeSessions[fingerprint], current.sessionID == sessionID else {
            return false
        }
        await current.session.updateScope(peer.grantedScope)
        guard requiredScope <= peer.grantedScope,
            !requiresRemoteTakeover || peer.allowsRemoteTakeover
        else {
            return false
        }
        let closeStalled: @Sendable () async -> Void = { [weak self] in
            await self?.closeSessionIfCurrent(fingerprint: fingerprint, sessionID: sessionID)
        }
        let result = await Self.emitWithTimeout(
            session: current.session,
            event: event,
            requiredScope: requiredScope,
            timeout: Self.broadcastTimeout,
            onTimeout: closeStalled
        )
        switch result {
        case .success:
            return true
        case .failure(DeviceLinkError.frameTooLarge):
            return false
        case .failure:
            await closeStalled()
            return false
        }
    }

    /// Reads every connected device's record again, as when another program changed what is kept.
    public func refreshPeers() async {
        authorizationGeneration &+= 1
        let entries = Array(activeSessions.values)
        for entry in entries {
            if let existing = await lookupPeer(entry.fingerprint) {
                guard activeSessions[entry.fingerprint]?.sessionID == entry.sessionID else { continue }
                await entry.session.updateScope(existing.grantedScope)
            } else if let removed = removeSessionIfCurrent(fingerprint: entry.fingerprint, sessionID: entry.sessionID) {
                await removed.session.revokeAndClose()
            }
        }
    }

    /// Number of currently connected, authenticated peers.
    public var connectedPeerCount: Int { activeSessions.count }

    /// The paired devices with a link open now.
    public var connectedPeers: Set<UUID> { Set(activeSessions.values.map(\.peerID)) }

    /// Pushes a live streaming event frame to all connected peers whose live paired record
    /// still authorizes `requiredScope`.
    public func broadcastEvent(_ event: LinkStreamEvent, requiredScope: DeviceLinkScope = .approve) async {
        let entries = Array(activeSessions.values)
        guard !entries.isEmpty else { return }
        var authorized: [ActivePeerSession] = []
        authorized.reserveCapacity(entries.count)
        for entry in entries {
            guard activeSessions[entry.fingerprint]?.sessionID == entry.sessionID else { continue }
            guard let peer = await lookupPeer(entry.fingerprint) else {
                if let removed = removeSessionIfCurrent(fingerprint: entry.fingerprint, sessionID: entry.sessionID) {
                    await removed.session.revokeAndClose()
                }
                continue
            }
            guard activeSessions[entry.fingerprint]?.sessionID == entry.sessionID else { continue }
            await entry.session.updateScope(peer.grantedScope)
            guard requiredScope <= peer.grantedScope else { continue }
            authorized.append(entry)
        }
        guard !authorized.isEmpty else { return }
        let timeout = Self.broadcastTimeout
        await withTaskGroup(of: Void.self) { group in
            for entry in authorized {
                let closeStalled: @Sendable () async -> Void = { [weak self] in
                    await self?.closeSessionIfCurrent(
                        fingerprint: entry.fingerprint,
                        sessionID: entry.sessionID
                    )
                }
                group.addTask {
                    let result = await Self.emitWithTimeout(
                        session: entry.session,
                        event: event,
                        requiredScope: requiredScope,
                        timeout: timeout,
                        onTimeout: closeStalled
                    )
                    switch result {
                    case .success:
                        break
                    case .failure(DeviceLinkError.frameTooLarge):
                        break
                    case .failure:
                        await closeStalled()
                    }
                }
            }
        }
    }

    /// Convenience helper to broadcast a live `RemoteAgentStreamEvent` for `sessionID` only to `.approve`+ peers.
    public func broadcastAgentEvent(_ event: RemoteAgentStreamEvent, sessionID: UUID) async {
        guard let wire = try? event.toLinkEvent(sessionID: sessionID) else { return }
        await broadcastEvent(wire, requiredScope: .approve)
    }

    private func clearListenerTask(id: UUID) {
        guard listenerTaskID == id else { return }
        listenerTaskID = nil
        listenerTask = nil
    }

    private func removeSessionIfCurrent(fingerprint: String, sessionID: UUID) -> ActivePeerSession? {
        guard activeSessions[fingerprint]?.sessionID == sessionID else { return nil }
        return activeSessions.removeValue(forKey: fingerprint)
    }

    /// Lets go of a session that closed, and says its device left unless another session took its place.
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
        fingerprint: String,
        sessionID: UUID,
        required: DeviceLinkScope
    ) async -> Result<PeerContext, DeviceLinkError> {
        guard activeSessions[fingerprint]?.sessionID == sessionID else {
            return .failure(.peerRevoked)
        }
        guard let existing = await lookupPeer(fingerprint) else {
            if let removed = removeSessionIfCurrent(fingerprint: fingerprint, sessionID: sessionID) {
                await removed.session.revokeAndClose()
            }
            return .failure(.peerRevoked)
        }
        guard let current = activeSessions[fingerprint], current.sessionID == sessionID else {
            return .failure(.peerRevoked)
        }
        await current.session.updateScope(existing.grantedScope)
        guard required <= existing.grantedScope else {
            return .failure(.unauthorizedScope(required: required, granted: existing.grantedScope))
        }
        return .success(
            PeerContext(
                peerID: existing.id,
                peerName: existing.name,
                peerKind: existing.kind,
                publicKeyFingerprint: fingerprint,
                effectiveScope: existing.grantedScope,
                sessionID: sessionID,
                allowsRemoteTakeover: existing.allowsRemoteTakeover
            )
        )
    }

    private func enqueueIncoming(pipe: any LinkPipe) async {
        guard pendingHandshakes.count < Self.maxPendingHandshakes else {
            await pipe.close()
            return
        }
        let handshakeID = UUID()
        let task = Task { [weak self] in
            guard let self else {
                await pipe.close()
                return
            }
            await self.acceptIncoming(pipe: pipe, handshakeID: handshakeID)
        }
        pendingHandshakes[handshakeID] = task
    }

    private func acceptIncoming(pipe: any LinkPipe, handshakeID: UUID) async {
        defer { pendingHandshakes.removeValue(forKey: handshakeID) }

        let expectedGeneration = hostingGeneration
        let activeInvite = activePairing?.invite.isExpired() == false ? activePairing?.invite : nil
        let pairingSecret = activeInvite?.preSharedSecretData
        let pairingID = activeInvite == nil ? nil : activePairingID
        let lookupPeerFn = self.lookupPeer
        do {
            // Resolve empty PSK for already-paired peers so they can reconnect even while a pairing invite is active.
            let channel = try await SecureChannel.establish(
                over: pipe,
                localIdentity: identity,
                isInitiator: false,
                preSharedSecret: pairingSecret,
                timeout: Self.handshakeTimeout,
                resolvePSK: { peerFingerprint in
                    if await lookupPeerFn(peerFingerprint) != nil {
                        return Data()
                    }
                    return pairingSecret ?? Data()
                }
            )

            guard !Task.isCancelled, hostingGeneration == expectedGeneration, listenerTask != nil else {
                await channel.close()
                return
            }

            let peer = channel.peer
            let grantedScope: DeviceLinkScope
            if channel.asksToLink {
                guard let linked = await askPerson(about: channel) else { return }
                grantedScope = linked.grantedScope
            } else if let existing = await lookupPeer(peer.fingerprint) {
                grantedScope = existing.grantedScope
            } else if channel.usesSecret,
                let pairingID,
                activePairingID == pairingID,
                activePairing?.invite.isExpired() == false,
                hostingGeneration == expectedGeneration,
                listenerTask != nil
            {
                // Consume the single-use invite before suspending on persistence so concurrent handshakes cannot reuse it.
                let defaultScope = activePairing?.grantedScope ?? .approve
                activePairing = nil
                activePairingID = nil
                let linked = LinkedDevice(
                    id: peer.deviceID,
                    name: peer.displayName,
                    kind: peer.kind,
                    publicKeyFingerprint: peer.fingerprint,
                    publicKeyData: peer.publicKeyData,
                    grantedScope: defaultScope,
                    routes: []
                )
                await onPeerPaired(linked)
                grantedScope = defaultScope
            } else {
                await channel.close()
                return
            }

            guard !Task.isCancelled, hostingGeneration == expectedGeneration, listenerTask != nil else {
                await channel.close()
                return
            }

            let sessionID = UUID()
            let session = LinkSession(channel: channel, grantedScope: grantedScope)
            for cap in capabilities {
                let guarded = AuthorizingLinkCapability(inner: cap) { [weak self] required in
                    guard let self else { return .failure(.peerRevoked) }
                    return await self.authorizeCall(
                        fingerprint: peer.fingerprint,
                        sessionID: sessionID,
                        required: required
                    )
                }
                await session.register(guarded)
            }
            let watchStream = await session.subscribeEvents(capability: Self.lifecycleEventCapability)

            // Re-verify persisted pairing, and live scope for both new pairings
            // (guarding failed `onPeerPaired` persistence) and reconnects before admitting the session.
            // Any concurrent revoke or scope update increments `authorizationGeneration`,
            // invalidating this pending admission before installation.
            let expectedAuthGeneration = authorizationGeneration
            let recheckedPeer = await lookupPeer(peer.fingerprint)
            if let currentPeer = recheckedPeer {
                await session.updateScope(currentPeer.grantedScope)
            }

            guard !Task.isCancelled,
                hostingGeneration == expectedGeneration,
                authorizationGeneration == expectedAuthGeneration,
                listenerTask != nil,
                let currentPeer = recheckedPeer
            else {
                await session.close()
                return
            }

            let entry = ActivePeerSession(
                sessionID: sessionID,
                peerID: currentPeer.id,
                fingerprint: peer.fingerprint,
                session: session
            )
            // Atomically replace any existing session before awaiting displaced teardown so no await
            // can interleave between validation, map installation, and replacement.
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

    /// Notes that the person confirmed the number of the request `id`, or canceled it.
    public func answerLinkRequest(_ id: UUID, connects: Bool) async {
        guard let asking, asking.id == id, asking.linked == nil else { return }
        guard connects else {
            desk.close(id, canceled: true)
            return await closeLinkRequest(id, .canceled)
        }
        do { try await agree(.person, to: id) } catch { await closeLinkRequest(id) }
    }

    /// Asks the person about the device on `channel`, and answers its record
    /// once both screens agreed and it said it is ready. Nothing is kept before.
    private func askPerson(about channel: SecureChannel) async -> LinkedDevice? {
        let id = UUID()
        let peer = channel.peer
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
            // Closing the request takes a question off the screen that wasn't there yet.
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

    /// Keeps the device once both screens agreed, and tells it so. The question
    /// goes first, so nobody can cancel a device that is already kept.
    private func agree(_ party: LinkRequestDesk.Party, to id: UUID) async throws {
        guard desk.agree(id, party) else { return }
        await onLinkRequest?(id, nil)
        guard let asked = asking, asked.id == id else { return }
        let peer = asked.channel.peer
        let device = LinkedDevice(
            id: peer.deviceID, name: peer.displayName, kind: peer.kind, publicKeyFingerprint: peer.fingerprint,
            publicKeyData: peer.publicKeyData, grantedScope: asked.scope, routes: [])
        asking?.linked = device
        await onPeerPaired(device)
        guard await lookupPeer(peer.fingerprint) != nil else { throw DeviceLinkError.transportClosed }
        try await asked.channel.send(.link(.linked))
    }

    private func refuse(_ channel: SecureChannel, _ refusal: LinkRefusal) async -> LinkedDevice? {
        try? await channel.send(.link(.refused(refusal)))
        await channel.close()
        return nil
    }

    /// Ends the request `id` without going on, telling a device that isn't kept
    /// why. It stops counting before anything waits, so no answer still on its
    /// way links the device.
    private func closeLinkRequest(_ id: UUID, _ refusal: LinkRefusal? = nil) async {
        guard let asked = asking, asked.id == id else { return }
        asking = nil
        desk.close(id)
        await onLinkRequest?(id, nil)
        if let refusal, asked.linked == nil { try? await asked.channel.send(.link(.refused(refusal))) }
        await asked.channel.close()
    }

    private nonisolated static func emitWithTimeout(
        session: LinkSession,
        event: LinkStreamEvent,
        requiredScope: DeviceLinkScope,
        timeout: Duration,
        onTimeout: @escaping @Sendable () async -> Void
    ) async -> Result<Void, Error> {
        let state = Mutex(false)
        return await withTaskGroup(of: Result<Void, Error>.self) { group in
            group.addTask {
                let result: Result<Void, Error>
                do {
                    try await session.emit(event: event, requiredScope: requiredScope)
                    result = .success(())
                } catch {
                    result = .failure(error)
                }
                state.withLock { $0 = true }
                return result
            }
            group.addTask {
                do {
                    try await Task.sleep(for: timeout)
                } catch {
                    return .failure(error)
                }
                let timedOut = state.withLock { finished -> Bool in
                    if finished { return false }
                    finished = true
                    return true
                }
                if timedOut {
                    await onTimeout()
                }
                return .failure(DeviceLinkError.timeout)
            }
            let result = await group.next() ?? .failure(DeviceLinkError.transportClosed)
            group.cancelAll()
            return result
        }
    }
}
