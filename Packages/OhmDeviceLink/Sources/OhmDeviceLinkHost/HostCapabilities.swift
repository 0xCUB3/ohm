import Foundation
import OhmAgentRuntime
import OhmCore
import OhmDeviceLink

// MARK: - Mac-Only Modular Host Capabilities (Never Linked by iOS!)

/// Tabs & Handoff capability backed structurally by `LinkBrowserView`.
/// Because `LinkBrowserView` has no `includePrivate` parameter, Private Spaces are structurally unrepresentable.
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
            let tabs = await fetchShareableTabs()
            let data = try JSONEncoder().encode(tabs)
            return LinkReply(callID: call.callID, payload: data)
        case "send":
            let req = try JSONDecoder().decode(SendTabRequest.self, from: call.payload)
            let ok = await onReceiveSharedTab(req, peer)
            return LinkReply(callID: call.callID, ok: ok, errorMessage: ok ? nil : "Rejected non-web URL")
        default:
            return .failure(callID: call.callID, message: "Unknown tabs method '\(call.method)'")
        }
    }
}

/// Agent Relay capability routing remote Ask chats into the Mac's native Ask/Harness execution path.
/// Listing and reading chats needs `.tabsOnly`; chatting, steering and stopping need `.approve` (the Mac's
/// Trust Dial still gates page actions); one-shot `run` keeps requiring `.fullControl`.
public final class AgentRelayCapability: LinkCapability, @unchecked Sendable {
    public let id = "agents"
    private let onRunRemoteAsk: @Sendable (RemoteAskRequest, PeerContext) async -> RemoteAskResponse
    private let onListChatSessions: @Sendable () async -> [RemoteChatSessionSummary]
    private let onFetchChatSession: @Sendable (UUID) async -> RemoteChatSessionDetail?
    private let onSendChatMessage: @Sendable (RemoteChatSendRequest, PeerContext) async -> RemoteChatSessionDetail?
    private let onStopChatSession: @Sendable (UUID, PeerContext) async -> Bool
    private let onFetchProviderSettings: @Sendable (Bool) async -> RemoteProviderSettingsSnapshot?
    private let onUpdateProviderSettings:
        @Sendable (RemoteProviderSettingsPatch, PeerContext) async -> RemoteProviderSettingsSnapshot?

    public init(
        onListChatSessions: @escaping @Sendable () async -> [RemoteChatSessionSummary] = { [] },
        onFetchChatSession: @escaping @Sendable (UUID) async -> RemoteChatSessionDetail? = { _ in nil },
        onSendChatMessage: @escaping @Sendable (RemoteChatSendRequest, PeerContext) async -> RemoteChatSessionDetail? =
            { _, _ in nil },
        onStopChatSession: @escaping @Sendable (UUID, PeerContext) async -> Bool = { _, _ in false },
        onFetchProviderSettings: @escaping @Sendable (Bool) async -> RemoteProviderSettingsSnapshot? = { _ in nil },
        onUpdateProviderSettings:
            @escaping @Sendable (RemoteProviderSettingsPatch, PeerContext) async -> RemoteProviderSettingsSnapshot? = {
                _, _ in nil
            },
        onRunRemoteAsk: @escaping @Sendable (RemoteAskRequest, PeerContext) async -> RemoteAskResponse
    ) {
        self.onRunRemoteAsk = onRunRemoteAsk
        self.onListChatSessions = onListChatSessions
        self.onFetchChatSession = onFetchChatSession
        self.onSendChatMessage = onSendChatMessage
        self.onStopChatSession = onStopChatSession
        self.onFetchProviderSettings = onFetchProviderSettings
        self.onUpdateProviderSettings = onUpdateProviderSettings
    }

    public func minimumScope(for method: String) -> DeviceLinkScope {
        switch method {
        case "list", "sessions", "session", "settings": return .tabsOnly
        case "send", "stop", "updateSettings": return .approve
        default: return .fullControl
        }
    }

    public func serve(_ call: LinkCall, peer: PeerContext) async throws -> LinkReply {
        switch call.method {
        case "run":
            let req = try JSONDecoder().decode(RemoteAskRequest.self, from: call.payload)
            let response = await onRunRemoteAsk(req, peer)
            let data = try JSONEncoder().encode(response)
            return LinkReply(callID: call.callID, ok: response.accepted, payload: data)
        case "sessions":
            return LinkReply(callID: call.callID, payload: try JSONEncoder().encode(await onListChatSessions()))
        case "session":
            let req = try JSONDecoder().decode(RemoteChatSessionRequest.self, from: call.payload)
            return try Self.detailReply(call, await onFetchChatSession(req.sessionID))
        case "send":
            let req = try JSONDecoder().decode(RemoteChatSendRequest.self, from: call.payload)
            return try Self.detailReply(call, await onSendChatMessage(req, peer))
        case "stop":
            let req = try JSONDecoder().decode(RemoteChatSessionRequest.self, from: call.payload)
            let ok = await onStopChatSession(req.sessionID, peer)
            return LinkReply(
                callID: call.callID, ok: ok, payload: try JSONEncoder().encode(ok),
                errorMessage: ok ? nil : Self.unavailable)
        case "settings":
            let req =
                (try? JSONDecoder().decode(RemoteProviderSettingsRequest.self, from: call.payload))
                ?? RemoteProviderSettingsRequest()
            guard let snapshot = await onFetchProviderSettings(req.forceRefresh) else {
                return .failure(callID: call.callID, message: "Provider settings unavailable on this Mac")
            }
            return LinkReply(callID: call.callID, payload: try JSONEncoder().encode(snapshot))
        case "updateSettings":
            let patch = try JSONDecoder().decode(RemoteProviderSettingsPatch.self, from: call.payload)
            guard let snapshot = await onUpdateProviderSettings(patch, peer) else {
                return .failure(callID: call.callID, message: "Provider settings unavailable on this Mac")
            }
            return LinkReply(callID: call.callID, payload: try JSONEncoder().encode(snapshot))
        default:
            return .failure(callID: call.callID, message: "Unknown agents method '\(call.method)'")
        }
    }

    private static let unavailable = "Chat unavailable on this Mac"

    private static func detailReply(_ call: LinkCall, _ detail: RemoteChatSessionDetail?) throws -> LinkReply {
        guard let detail else { return .failure(callID: call.callID, message: unavailable) }
        return LinkReply(callID: call.callID, payload: try JSONEncoder().encode(detail))
    }
}

/// An Ask thread as the Mac app tracks it; the projection below resolves its Space and messages from `BrowserStore`.
public struct RemoteChatThreadRef: Sendable, Equatable {
    public let id: UUID
    public let spaceID: UUID
    public let title: String
    public let updatedAt: Date
    public let workspaceName: String?
    public let workspacePath: String?

    public init(
        id: UUID,
        spaceID: UUID,
        title: String,
        updatedAt: Date,
        workspaceName: String? = nil,
        workspacePath: String? = nil
    ) {
        self.id = id
        self.spaceID = spaceID
        self.title = title
        self.updatedAt = updatedAt
        self.workspaceName = workspaceName
        self.workspacePath = workspacePath
    }
}

/// Read-only Ask chat facade handed to the Agent Relay. Like `LinkBrowserView`, it has NO `includePrivate`
/// parameter: threads in Private or locked Spaces resolve to nothing, so they never reach the wire.
@MainActor
public struct LinkChatView {
    private let store: BrowserStore

    public init(store: BrowserStore) {
        self.store = store
    }

    /// The Space a remote chat may live in: present, not Private, and not locked.
    public func shareableSpace(_ id: UUID) -> BrowserSpace? {
        store.space(id).flatMap { $0.kind != .private && !$0.isLocked ? $0 : nil }
    }

    /// Where a new remote chat starts: the active Space when shareable, otherwise the first shareable Space.
    public func defaultSpaceID() -> UUID? {
        shareableSpace(store.activeSpaceID)?.id ?? store.spaces.first { shareableSpace($0.id) != nil }?.id
    }

    /// Running chats first, then most recently updated. `liveText` overrides a streaming message's buffered text.
    public func summaries(threads: [RemoteChatThreadRef], liveText: [UUID: String] = [:]) -> [RemoteChatSessionSummary]
    {
        threads.compactMap { detail(thread: $0, liveText: liveText)?.session }
            .sorted { ($0.isRunning ? 1 : 0, $0.updatedAt) > ($1.isRunning ? 1 : 0, $1.updatedAt) }
    }

    public func detail(thread: RemoteChatThreadRef, liveText: [UUID: String] = [:]) -> RemoteChatSessionDetail? {
        guard let space = shareableSpace(thread.spaceID) else { return nil }
        let messages = store.askMessages.filter { $0.spaceID == space.id && $0.threadID == thread.id }
        let mapped = messages.map { msg in
            let live = liveText[msg.id].flatMap { $0.isEmpty ? nil : $0 }
            return RemoteChatMessage(
                id: msg.id,
                role: msg.role.rawValue,
                text: live ?? (msg.text.isEmpty ? msg.error ?? "" : msg.text),
                timestamp: msg.timestamp,
                isStreaming: msg.isStreaming,
                routeLabel: msg.route?.footnote()
            )
        }
        let preview = (mapped.last { !$0.text.isEmpty }?.text ?? "")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = RemoteChatSessionSummary(
            id: thread.id,
            title: thread.title,
            spaceName: space.name,
            preview: preview.count > 160 ? String(preview.prefix(160)) + "…" : preview,
            modelLabel: mapped.last { $0.role == AskMessage.Role.assistant.rawValue && $0.routeLabel != nil }?
                .routeLabel,
            workspaceName: thread.workspaceName,
            workspacePath: thread.workspacePath,
            updatedAt: max(thread.updatedAt, messages.last?.timestamp ?? .distantPast),
            isRunning: mapped.contains { $0.isStreaming },
            messageCount: mapped.count
        )
        return RemoteChatSessionDetail(session: summary, messages: mapped)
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
            let req = try JSONDecoder().decode(RemoteApprovalDecisionRequest.self, from: call.payload)
            let ok = await onDecision(req, peer)
            return LinkReply(callID: call.callID, ok: ok, errorMessage: ok ? nil : "Approval no longer pending")
        default:
            return .failure(callID: call.callID, message: "Unknown approvals method '\(call.method)'")
        }
    }
}

/// Tracks pending remote tool approvals with bounded timeouts and cancellation safety,
/// guaranteeing every registered continuation resumes exactly once.
public actor RemoteApprovalBroker {
    // MARK: - Types

    private struct Entry {
        let sessionID: UUID
        let turnID: UUID
        let messageID: UUID
        let continuation: CheckedContinuation<Bool, Never>
        var timeoutTask: Task<Void, Never>?
        let onCleared: @Sendable (UUID, UUID) async -> Void
    }

    // MARK: - Variables

    public let timeout: Duration
    private var entries: [UUID: Entry] = [:]

    // MARK: - Initializers

    public init(timeout: Duration = .seconds(180)) {
        self.timeout = timeout
    }

    // MARK: - Actions

    public func request(
        approvalID: UUID,
        sessionID: UUID,
        turnID: UUID,
        messageID: UUID,
        onRegistered: @Sendable @escaping () async -> Void = {},
        onCleared: @Sendable @escaping (UUID, UUID) async -> Void = { _, _ in }
    ) async -> Bool {
        guard !Task.isCancelled else { return false }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: false)
                    return
                }
                if let displaced = entries.removeValue(forKey: approvalID) {
                    displaced.timeoutTask?.cancel()
                    Task { await displaced.onCleared(displaced.sessionID, displaced.messageID) }
                    displaced.continuation.resume(returning: false)
                }
                let timeoutDuration = timeout
                let timeoutTask = Task { [weak self] in
                    do {
                        try await Task.sleep(for: timeoutDuration)
                    } catch {
                        return
                    }
                    guard !Task.isCancelled else { return }
                    await self?.cancel(approvalID: approvalID)
                }
                entries[approvalID] = Entry(
                    sessionID: sessionID,
                    turnID: turnID,
                    messageID: messageID,
                    continuation: continuation,
                    timeoutTask: timeoutTask,
                    onCleared: onCleared
                )
                Task { [weak self] in
                    guard let self, await self.isPending(approvalID: approvalID) else { return }
                    await onRegistered()
                    if await !self.isPending(approvalID: approvalID) {
                        await onCleared(sessionID, messageID)
                    }
                }
            }
        } onCancel: {
            Task { await self.cancel(approvalID: approvalID) }
        }
    }

    public func answer(
        approvalID: UUID,
        approved: Bool,
        isTurnActive: @Sendable (UUID, UUID) async -> Bool = { _, _ in true }
    ) async -> (answered: Bool, sessionID: UUID?, messageID: UUID?) {
        guard let entry = entries[approvalID] else {
            return (false, nil, nil)
        }
        let active = await isTurnActive(entry.sessionID, entry.turnID)
        guard let resolved = entries.removeValue(forKey: approvalID) else {
            return (false, nil, nil)
        }
        resolved.timeoutTask?.cancel()
        await resolved.onCleared(resolved.sessionID, resolved.messageID)
        resolved.continuation.resume(returning: active ? approved : false)
        return (active, resolved.sessionID, resolved.messageID)
    }

    public func cancel(approvalID: UUID) async {
        guard let entry = entries.removeValue(forKey: approvalID) else { return }
        entry.timeoutTask?.cancel()
        await entry.onCleared(entry.sessionID, entry.messageID)
        entry.continuation.resume(returning: false)
    }

    public func denyAll(sessionID: UUID, turnID: UUID?) async {
        var matching: [Entry] = []
        for (id, entry) in entries where entry.sessionID == sessionID && (turnID == nil || entry.turnID == turnID) {
            matching.append(entry)
            entries.removeValue(forKey: id)
        }
        for entry in matching {
            entry.timeoutTask?.cancel()
            await entry.onCleared(entry.sessionID, entry.messageID)
            entry.continuation.resume(returning: false)
        }
    }

    private func isPending(approvalID: UUID) -> Bool {
        entries[approvalID] != nil
    }
}

/// Vitals & Memory Reclaim capability (`vitals.read` = `.tabsOnly`, `vitals.reclaim` = `.fullControl`).
public final class VitalsLinkCapability: LinkCapability, @unchecked Sendable {
    public let id = "vitals"
    private let onReadVitals: @Sendable () async -> RemoteVitalsSnapshot
    private let onReclaimMemory: @Sendable () async -> Int

    public init(
        onReadVitals: @escaping @Sendable () async -> RemoteVitalsSnapshot,
        onReclaimMemory: @escaping @Sendable () async -> Int
    ) {
        self.onReadVitals = onReadVitals
        self.onReclaimMemory = onReclaimMemory
    }

    public func minimumScope(for method: String) -> DeviceLinkScope {
        method == "reclaim" ? .fullControl : .tabsOnly
    }

    public func serve(_ call: LinkCall, peer: PeerContext) async throws -> LinkReply {
        switch call.method {
        case "read":
            let snap = await onReadVitals()
            return LinkReply(callID: call.callID, payload: try JSONEncoder().encode(snap))
        case "reclaim":
            let freedMB = await onReclaimMemory()
            return LinkReply(callID: call.callID, payload: try JSONEncoder().encode(freedMB))
        default:
            return .failure(callID: call.callID, message: "Unknown vitals method '\(call.method)'")
        }
    }
}

// MARK: - On-Demand Tailscale Route Probe (Strictly Lazy — Never Runs at State 0!)

public enum TailscaleRouteProbe {
    /// Checks if Tailscale is running on this Mac and returns its MagicDNS HTTPS route, if available.
    /// Runs ONLY when the user opens the Pairing sheet or explicitly clicks "Detect Tailnet" — never at State 0.
    public static func detectTailscaleRoute() async -> LinkRoute? {
        #if os(macOS)
            let candidates = [
                "/usr/local/bin/tailscale",
                "/opt/homebrew/bin/tailscale",
                "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
            ]
            guard let bin = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
                return nil
            }
            return await withCheckedContinuation { cont in
                DispatchQueue.global(qos: .utility).async {
                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: bin)
                    proc.arguments = ["status", "--json"]
                    let pipe = Pipe()
                    proc.standardOutput = pipe
                    proc.standardError = FileHandle.nullDevice
                    do {
                        try proc.run()
                        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
                        timer.schedule(deadline: .now() + .seconds(3))
                        timer.setEventHandler {
                            if proc.isRunning { proc.terminate() }
                        }
                        timer.resume()
                        let data = pipe.fileHandleForReading.readDataToEndOfFile()
                        proc.waitUntilExit()
                        timer.cancel()
                        guard proc.terminationStatus == 0 else {
                            cont.resume(returning: nil)
                            return
                        }
                        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                            let selfNode = json["Self"] as? [String: Any],
                            let rawDNS = selfNode["DNSName"] as? String
                        else {
                            cont.resume(returning: nil)
                            return
                        }
                        let dns = rawDNS.trimmingCharacters(in: CharacterSet(charactersIn: "."))
                        guard !dns.isEmpty else {
                            cont.resume(returning: nil)
                            return
                        }
                        cont.resume(returning: LinkRoute(kind: .tailscaleHTTPS, endpoint: "https://\(dns)"))
                    } catch {
                        cont.resume(returning: nil)
                    }
                }
            }
        #else
            return nil
        #endif
    }
}

// MARK: - Opt-In Mac Host Server (Zero Sockets Unless Hosting Is Explicitly Enabled)

public actor DeviceLinkHostServer {
    public let identity: DeviceIdentity
    private let transport: any LinkListenerTransport
    private var capabilities: [any LinkCapability] = []
    private var activeSessions: [UUID: LinkSession] = [:]
    private var activePairing: ActivePairingCeremony?
    private var listenerTask: Task<Void, Never>?
    private var lookupPeer: @Sendable (String) async -> LinkedDevice?
    private var lookupTrustDial: @Sendable () async -> TrustDialMode
    private var onPeerPaired: @Sendable (LinkedDevice) async -> Void

    public init(
        identity: DeviceIdentity,
        transport: any LinkListenerTransport,
        lookupPeer: @escaping @Sendable (String) async -> LinkedDevice?,
        lookupTrustDial: @escaping @Sendable () async -> TrustDialMode,
        onPeerPaired: @escaping @Sendable (LinkedDevice) async -> Void
    ) {
        self.identity = identity
        self.transport = transport
        self.lookupPeer = lookupPeer
        self.lookupTrustDial = lookupTrustDial
        self.onPeerPaired = onPeerPaired
    }

    public func register(_ capability: any LinkCapability) {
        capabilities.append(capability)
    }

    public func startPairingCeremony(routes: [LinkRoute]) -> DeviceInvitePayload {
        let ceremony = ActivePairingCeremony(identity: identity, routes: routes)
        activePairing = ceremony
        return ceremony.invite
    }

    public func cancelPairingCeremony() {
        activePairing = nil
    }

    public func startHosting() {
        guard listenerTask == nil else { return }
        let stream = transport.listen(
            serviceName: identity.name,
            deviceKind: identity.kind,
            fingerprintPrefix: identity.shortFingerprint
        )
        listenerTask = Task { [weak self] in
            do {
                for try await pipe in stream {
                    await self?.acceptIncoming(pipe: pipe)
                }
            } catch {
                // Listener stopped or cancelled cleanly.
            }
        }
    }

    public func stopHosting() async {
        listenerTask?.cancel()
        listenerTask = nil
        await transport.stopListening()
        for (_, session) in activeSessions {
            await session.close()
        }
        activeSessions.removeAll()
    }

    public func revokePeer(id: UUID) async {
        if let session = activeSessions.removeValue(forKey: id) {
            await session.revokeAndClose()
        }
    }

    public func updatePeerScope(id: UUID, scope: DeviceLinkScope, trustDial: TrustDialMode) async {
        if let session = activeSessions[id] {
            await session.updateScope(scope, hostTrustDial: trustDial)
        }
    }

    public func updateAllTrustDials(_ trustDial: TrustDialMode) async {
        for (peerID, session) in activeSessions {
            if let existing = await lookupPeer(session.channel.peer.fingerprint) {
                await session.updateScope(existing.grantedScope, hostTrustDial: trustDial)
            } else {
                activeSessions.removeValue(forKey: peerID)
                await session.revokeAndClose()
            }
        }
    }

    /// Number of currently connected, authenticated peers.
    public var connectedPeerCount: Int { activeSessions.count }

    /// Pushes a live streaming event frame to all connected peers whose `DeviceLinkGate` authorizes `requiredScope`.
    public func broadcastEvent(_ event: LinkStreamEvent, requiredScope: DeviceLinkScope = .approve) async {
        for (peerID, session) in activeSessions {
            do {
                try await session.emit(event: event, requiredScope: requiredScope)
            } catch DeviceLinkError.frameTooLarge {
                continue
            } catch {
                activeSessions.removeValue(forKey: peerID)
                await session.close()
            }
        }
    }

    /// Convenience helper to broadcast a live `RemoteAgentStreamEvent` for `sessionID` only to `.approve`+ peers.
    public func broadcastAgentEvent(_ event: RemoteAgentStreamEvent, sessionID: UUID) async {
        guard let wire = try? event.toLinkEvent(sessionID: sessionID) else { return }
        await broadcastEvent(wire, requiredScope: .approve)
    }

    private func acceptIncoming(pipe: any LinkPipe) async {
        let pairingSecret = activePairing?.invite.isExpired() == false ? activePairing?.invite.preSharedSecretData : nil
        do {
            // Try paired reconnect first (no PSK), or pairing handshake if a ceremony is active.
            let channel: SecureChannel
            if let pairingSecret {
                channel = try await SecureChannel.establish(
                    over: pipe,
                    localIdentity: identity,
                    isInitiator: false,
                    expectedPeerFingerprint: nil,
                    preSharedSecret: pairingSecret
                )
            } else {
                channel = try await SecureChannel.establish(
                    over: pipe,
                    localIdentity: identity,
                    isInitiator: false,
                    expectedPeerFingerprint: nil,
                    preSharedSecret: nil
                )
            }

            let peer = channel.peer
            let grantedScope: DeviceLinkScope
            if let existing = await lookupPeer(peer.fingerprint) {
                grantedScope = existing.grantedScope
            } else if pairingSecret != nil {
                // Default pairing scope: iPhone gets Approve, Mac-to-Mac gets symmetric Tabs Only!
                let defaultScope: DeviceLinkScope = peer.kind.isMac ? .tabsOnly : .approve
                let linked = LinkedDevice(
                    id: peer.deviceID,
                    name: peer.name,
                    kind: peer.kind,
                    publicKeyFingerprint: peer.fingerprint,
                    publicKeyData: peer.publicKeyData,
                    grantedScope: defaultScope,
                    routes: []
                )
                await onPeerPaired(linked)
                grantedScope = defaultScope
                activePairing = nil
            } else {
                await channel.close()
                return
            }

            let trust = await lookupTrustDial()
            let session = LinkSession(channel: channel, grantedScope: grantedScope, hostTrustDial: trust)
            for cap in capabilities {
                await session.register(cap)
            }
            if let displaced = activeSessions.removeValue(forKey: peer.deviceID) {
                await displaced.close()
            }
            activeSessions[peer.deviceID] = session
            await session.start()
        } catch {
            await pipe.close()
        }
    }
}
