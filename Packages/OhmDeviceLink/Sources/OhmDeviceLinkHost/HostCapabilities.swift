import Foundation
import OhmAgentRuntime
import OhmCore
import OhmDeviceLink
import Synchronization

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
            return LinkReply(callID: call.callID, payload: try JSONEncoder().encode(snapshot.redactedForRemote()))
        case "updateSettings":
            let patch = try JSONDecoder().decode(RemoteProviderSettingsPatch.self, from: call.payload)
            let localOnlyFields = patch.localOnlyRemoteFields
            guard localOnlyFields.isEmpty else {
                return .failure(
                    callID: call.callID,
                    message:
                        "Modifying \(localOnlyFields.joined(separator: ", ")) is local-only and cannot be changed over Device Link."
                )
            }
            guard let snapshot = await onUpdateProviderSettings(patch, peer) else {
                return .failure(callID: call.callID, message: "Provider settings unavailable on this Mac")
            }
            return LinkReply(callID: call.callID, payload: try JSONEncoder().encode(snapshot.redactedForRemote()))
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
    private var activeSessions: [String: ActivePeerSession] = [:]
    private var pendingHandshakes: [UUID: Task<Void, Never>] = [:]
    private var activePairing: ActivePairingCeremony?
    private var activePairingID: UUID?
    private var listenerTask: Task<Void, Never>?
    private var listenerTaskID: UUID?
    private var hostingGeneration: UInt64 = 0
    private var authorizationGeneration: UInt64 = 0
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

    public var isHosting: Bool { listenerTask != nil }

    public func register(_ capability: any LinkCapability) {
        capabilities.append(capability)
    }

    public func startPairingCeremony(routes: [LinkRoute]) -> DeviceInvitePayload {
        let ceremony = ActivePairingCeremony(identity: identity, routes: routes)
        activePairing = ceremony
        activePairingID = UUID()
        return ceremony.invite
    }

    public func cancelPairingCeremony() {
        activePairing = nil
        activePairingID = nil
    }

    public func startHosting() {
        guard listenerTask == nil else { return }
        hostingGeneration &+= 1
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
        let handshakes = Array(pendingHandshakes.values)
        pendingHandshakes.removeAll()
        for task in handshakes {
            task.cancel()
        }
        await transport.stopListening()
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
                await removed.session.revokeAndClose()
            }
        }
    }

    public func revokePeer(fingerprint: String) async {
        authorizationGeneration &+= 1
        if let entry = activeSessions.removeValue(forKey: fingerprint) {
            await entry.session.revokeAndClose()
        }
    }

    public func updatePeerScope(id: UUID, scope: DeviceLinkScope, trustDial: TrustDialMode) async {
        authorizationGeneration &+= 1
        let matching = activeSessions.values.filter { $0.peerID == id }
        for entry in matching {
            await entry.session.updateScope(scope, hostTrustDial: trustDial)
        }
    }

    public func updateAllTrustDials(_ trustDial: TrustDialMode) async {
        authorizationGeneration &+= 1
        let entries = Array(activeSessions.values)
        for entry in entries {
            if let existing = await lookupPeer(entry.fingerprint) {
                guard activeSessions[entry.fingerprint]?.sessionID == entry.sessionID else { continue }
                await entry.session.updateScope(existing.grantedScope, hostTrustDial: trustDial)
            } else if let removed = removeSessionIfCurrent(fingerprint: entry.fingerprint, sessionID: entry.sessionID) {
                await removed.session.revokeAndClose()
            }
        }
    }

    /// Number of currently connected, authenticated peers.
    public var connectedPeerCount: Int { activeSessions.count }

    /// Pushes a live streaming event frame to all connected peers whose live paired record and
    /// host Trust Dial still authorize `requiredScope`.
    public func broadcastEvent(_ event: LinkStreamEvent, requiredScope: DeviceLinkScope = .approve) async {
        let entries = Array(activeSessions.values)
        guard !entries.isEmpty else { return }
        let liveTrustDial = await lookupTrustDial()
        let ceiling = Self.scopeCeiling(for: liveTrustDial)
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
            await entry.session.updateScope(peer.grantedScope, hostTrustDial: liveTrustDial)
            let effectiveScope = min(peer.grantedScope, ceiling)
            guard requiredScope.rank <= effectiveScope.rank else { continue }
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
        let trustDial = await lookupTrustDial()
        guard let currentAfterTrust = activeSessions[fingerprint], currentAfterTrust.sessionID == sessionID else {
            return .failure(.peerRevoked)
        }
        let effectiveScope = min(existing.grantedScope, Self.scopeCeiling(for: trustDial))
        await currentAfterTrust.session.updateScope(existing.grantedScope, hostTrustDial: trustDial)
        guard required.rank <= effectiveScope.rank else {
            return .failure(.unauthorizedScope(required: required, granted: effectiveScope))
        }
        return .success(
            PeerContext(
                peerID: existing.id,
                peerName: existing.name,
                peerKind: existing.kind,
                publicKeyFingerprint: fingerprint,
                effectiveScope: effectiveScope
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
            let channel = try await Self.establishWithTimeout(
                over: pipe,
                localIdentity: identity,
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
            if let existing = await lookupPeer(peer.fingerprint) {
                grantedScope = existing.grantedScope
            } else if pairingSecret != nil,
                let pairingID,
                activePairingID == pairingID,
                activePairing?.invite.isExpired() == false,
                hostingGeneration == expectedGeneration,
                listenerTask != nil
            {
                // Consume the single-use invite before suspending on persistence so concurrent handshakes cannot reuse it.
                activePairing = nil
                activePairingID = nil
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
            } else {
                await channel.close()
                return
            }

            guard !Task.isCancelled, hostingGeneration == expectedGeneration, listenerTask != nil else {
                await channel.close()
                return
            }

            let trust = await lookupTrustDial()
            let sessionID = UUID()
            let session = LinkSession(channel: channel, grantedScope: grantedScope, hostTrustDial: trust)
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

            // Re-verify persisted pairing, live scope, and Trust Dial for both new pairings
            // (guarding failed `onPeerPaired` persistence) and reconnects before admitting the session.
            // Any concurrent revoke or scope/Trust Dial update increments `authorizationGeneration`,
            // invalidating this pending admission before installation.
            let expectedAuthGeneration = authorizationGeneration
            let recheckedPeer = await lookupPeer(peer.fingerprint)
            let finalTrust = await lookupTrustDial()
            if let currentPeer = recheckedPeer {
                await session.updateScope(currentPeer.grantedScope, hostTrustDial: finalTrust)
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
                _ = await self?.removeSessionIfCurrent(fingerprint: peer.fingerprint, sessionID: sessionID)
            }
            await session.start()
            if let displaced {
                await displaced.session.close()
            }
        } catch {
            await pipe.close()
        }
    }

    private static func scopeCeiling(for trustDial: TrustDialMode) -> DeviceLinkScope {
        switch trustDial {
        case .look: return .tabsOnly
        case .ask: return .approve
        case .handsFree: return .fullControl
        }
    }

    private nonisolated static func establishWithTimeout(
        over pipe: any LinkPipe,
        localIdentity: DeviceIdentity,
        preSharedSecret: Data?,
        timeout: Duration,
        resolvePSK: (@Sendable (_ peerFingerprint: String) async -> Data)? = nil
    ) async throws -> SecureChannel {
        let state = Mutex(false)
        do {
            return try await withThrowingTaskGroup(of: SecureChannel.self) { group in
                group.addTask {
                    let channel = try await SecureChannel.establish(
                        over: pipe,
                        localIdentity: localIdentity,
                        isInitiator: false,
                        expectedPeerFingerprint: nil,
                        preSharedSecret: preSharedSecret,
                        resolvePSK: resolvePSK
                    )
                    let won = state.withLock { finished -> Bool in
                        if finished { return false }
                        finished = true
                        return true
                    }
                    if !won {
                        await pipe.close()
                        throw CancellationError()
                    }
                    return channel
                }
                group.addTask {
                    try await Task.sleep(for: timeout)
                    let shouldClose = state.withLock { finished -> Bool in
                        if finished { return false }
                        finished = true
                        return true
                    }
                    if shouldClose {
                        await pipe.close()
                    }
                    throw DeviceLinkError.timeout
                }
                guard let channel = try await group.next() else {
                    throw DeviceLinkError.transportClosed
                }
                group.cancelAll()
                return channel
            }
        } catch {
            let shouldClose = state.withLock { finished -> Bool in
                if finished { return false }
                finished = true
                return true
            }
            if shouldClose {
                await pipe.close()
            }
            throw error
        }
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
