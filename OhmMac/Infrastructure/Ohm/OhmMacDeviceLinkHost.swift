import AppKit
import OSLog
import OhmAgentRuntime
import OhmCore
import OhmDeviceLink
import OhmDeviceLinkHost
import OhmMemory
import OhmPageProbe

/// Lets this Mac host Device Link: a paired iPhone, iPad or Mac lists and sends tabs,
/// and with Ask & Tabs access runs Ask threads here, serving only unlocked non-private Spaces.
@MainActor
final class OhmMacDeviceLinkHost: BrowserDeviceLinkHosting {
    // MARK: - Types

    /// The browser tools of one authenticated session, and its calls under way.
    @MainActor
    private final class RemoteBrowserClient {
        let peerID: UUID
        private let bridge: OhmOhmBrowserBridge
        private let dispatcher: AgentToolDispatcher
        private var calls: [UUID: Task<AgentToolResult, Never>] = [:]

        init(peerID: UUID, bridge: OhmOhmBrowserBridge, dispatcher: AgentToolDispatcher) {
            (self.peerID, self.bridge, self.dispatcher) = (peerID, bridge, dispatcher)
        }

        func dispatch(_ call: AgentToolCall, context: AgentPolicyContext) async -> AgentToolResult {
            let id = UUID()
            let task = Task { [dispatcher] in await dispatcher.dispatch(call, context: context) }
            calls[id] = task
            defer { calls[id] = nil }
            return await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                task.cancel()
            }
        }

        /// Stops what is under way, and lets no page be reached again.
        func end() {
            for call in calls.values { call.cancel() }
            bridge.release()
        }
    }

    private struct DetailRequestKey: Equatable {
        let threadID: UUID
        let session: RemoteChatSessionSummary
        let turnsPointer: UnsafeRawPointer?
        let turnsCount: Int
    }

    private struct InFlightDetail {
        let token: UUID
        let key: DetailRequestKey
        /// Held alive so `key.turnsPointer` cannot be freed or mutated via CoW while this request runs.
        let turns: [BrowserAskTurn]
        let task: Task<SessionDetailEncoder.EncodedDetail, Never>
    }

    /// Converts, caches settled turns for, JSON-encodes, and size-bounds session details off the main actor.
    private actor SessionDetailEncoder {
        struct EncodedDetail: Sendable {
            let detail: RemoteChatSessionDetail
            let messages: [RemoteChatMessage]
            let digests: [RemoteChatMessageDigest]
            let revision: Int
            let boundedByteCount: Int
        }

        private struct CachedTurn {
            let turn: BrowserAskTurn
            let prompt: RemoteChatMessage
            let promptDigest: UInt64
            let reply: RemoteChatMessage
            let replyDigest: UInt64
        }

        private static let maxCachedTurns = 256
        private var settledTurns: [UUID: CachedTurn] = [:]
        private var insertionOrder: [UUID] = []

        func encode(session: RemoteChatSessionSummary, turns: [BrowserAskTurn]) -> RemoteChatSessionDetail {
            encodeAll(session: session, turns: turns).detail
        }

        func encodeAll(session: RemoteChatSessionSummary, turns: [BrowserAskTurn]) -> EncodedDetail {
            var messages: [RemoteChatMessage] = []
            var digests: [RemoteChatMessageDigest] = []
            messages.reserveCapacity(turns.count * 2)
            digests.reserveCapacity(turns.count * 2)
            for turn in turns {
                if let cached = settledTurns[turn.id], cached.turn == turn {
                    messages.append(cached.prompt)
                    messages.append(cached.reply)
                    digests.append(RemoteChatMessageDigest(id: cached.prompt.id, digest: cached.promptDigest))
                    digests.append(RemoteChatMessageDigest(id: cached.reply.id, digest: cached.replyDigest))
                    continue
                }
                let (prompt, reply) = OhmMacDeviceLinkHost.messages(for: turn)
                let promptDigest = prompt.contentDigest
                let replyDigest = reply.contentDigest
                if !turn.state.isRunning {
                    cache(
                        turn: turn, prompt: prompt, promptDigest: promptDigest, reply: reply, replyDigest: replyDigest)
                } else {
                    settledTurns.removeValue(forKey: turn.id)
                }
                messages.append(prompt)
                messages.append(reply)
                digests.append(RemoteChatMessageDigest(id: prompt.id, digest: promptDigest))
                digests.append(RemoteChatMessageDigest(id: reply.id, digest: replyDigest))
            }
            let revision = RemoteChatSessionDetail.revision(of: digests)
            var versionedSession = session
            versionedSession.sessionRevision = revision
            let detail = RemoteChatSessionDetail(session: versionedSession, messages: messages).boundedForTransport()
            let boundedByteCount = (try? DeviceLinkCodec.encode(detail).count) ?? Int.max
            return EncodedDetail(
                detail: detail, messages: messages, digests: digests, revision: revision,
                boundedByteCount: boundedByteCount)
        }

        func delta(from encoded: EncodedDetail, request: RemoteChatSessionRequest?) -> RemoteChatSessionDetail {
            guard let request else { return encoded.detail }
            if let since = request.sinceRevision, since == encoded.revision {
                return RemoteChatSessionDetail(session: encoded.detail.session, messages: [], unchanged: true)
            }
            if let known = request.knownMessageDigests, !known.isEmpty {
                let knownMap = Dictionary(known.map { ($0.id, $0.digest) }, uniquingKeysWith: { _, last in last })
                var changedMessages: [RemoteChatMessage] = []
                var currentIDs = Set<UUID>()
                currentIDs.reserveCapacity(encoded.digests.count)
                for index in encoded.messages.indices {
                    let digest = encoded.digests[index]
                    currentIDs.insert(digest.id)
                    if knownMap[digest.id] != digest.digest {
                        changedMessages.append(encoded.messages[index])
                    }
                }
                let removedIDs = known.map(\.id).filter { !currentIDs.contains($0) }
                if changedMessages.isEmpty && removedIDs.isEmpty {
                    return RemoteChatSessionDetail(session: encoded.detail.session, messages: [], unchanged: true)
                }
                let candidate = RemoteChatSessionDetail(
                    session: encoded.detail.session,
                    messages: changedMessages,
                    isIncremental: true,
                    removedMessageIDs: removedIDs.isEmpty ? nil : removedIDs
                ).boundedForTransport()
                guard candidate.messages.count == changedMessages.count,
                    let candidateSize = try? DeviceLinkCodec.encode(candidate).count,
                    candidateSize < encoded.boundedByteCount
                else {
                    return encoded.detail
                }
                return candidate
            }
            return encoded.detail
        }

        func clear() {
            settledTurns.removeAll()
            insertionOrder.removeAll()
        }

        private func cache(
            turn: BrowserAskTurn, prompt: RemoteChatMessage, promptDigest: UInt64,
            reply: RemoteChatMessage, replyDigest: UInt64
        ) {
            if settledTurns[turn.id] == nil {
                insertionOrder.append(turn.id)
            }
            settledTurns[turn.id] = CachedTurn(
                turn: turn, prompt: prompt, promptDigest: promptDigest, reply: reply, replyDigest: replyDigest)
            while insertionOrder.count > Self.maxCachedTurns {
                let evicted = insertionOrder.removeFirst()
                settledTurns.removeValue(forKey: evicted)
            }
        }
    }

    // MARK: - Static Variables

    nonisolated private static let logger = Logger(subsystem: "app.ohm.browser", category: "DeviceLinkHost")
    /// How long a message waits for the text of its attached tabs, which the Mac it goes to can also read later.
    private static let excerptTimeout: Duration = .seconds(1)
    /// Allow a missed response past the usual minute between heartbeats.
    private static let presenceLifetime: TimeInterval = 90

    // MARK: - Variables

    private unowned let application: BrowserMacApplication
    let bridge: OhmDeviceLinkBridge
    let ask: @MainActor () -> AskSessionStore?
    private let transport: (DeviceIdentity) -> any LinkListenerTransport
    private let accessApprovals = BrowserAgentApprovals()
    private var pendingAccessRequests: Set<String> = []
    private let linkRequestPanel = DeviceLinkRequestPanel()
    private let mover: OhmChatMover
    private let takeover: OhmTakeoverHost
    private let screenShare: OhmScreenShareHost
    let delegation = DelegatedRepoHost()
    private var reports: [UUID: (peer: PeerContext, state: DevicePresenceReport, received: Date)] = [:]
    private var receipts: [UUID: (session: UUID, result: AsyncStream<Bool>.Continuation)] = [:]
    var server: DeviceLinkHostServer?
    /// By session, so what one session began never goes on in the next.
    private var remoteBrowserClients: [UUID: RemoteBrowserClient] = [:]
    private var streamSequenceByThread: [UUID: (turnID: UUID, sequence: Int)] = [:]
    private var eventContinuation: AsyncStream<(threadID: UUID, event: LinkStreamEvent)>.Continuation?
    private var eventBroadcastTask: Task<Void, Never>?
    private var chatsContinuation: AsyncStream<Void>.Continuation?
    private var chatsTask: Task<Void, Never>?
    private var foldersRead: Set<String> = []
    /// The worktrees being made for chats of other devices, by chat, since a device that hears nothing asks again.
    private var worktrees: [UUID: Task<(path: String, branch: String), any Error>] = [:]
    private let detailEncoder = SessionDetailEncoder()
    private var inFlightDetails: [UUID: InFlightDetail] = [:]
    private(set) var isHosting = false
    private(set) var listeningPort: UInt16?
    private(set) var connected: Set<UUID> = []

    // MARK: - Initializers

    init(
        application: BrowserMacApplication, bridge: OhmDeviceLinkBridge,
        ask: @escaping @MainActor () -> AskSessionStore?,
        transport: @escaping (DeviceIdentity) -> any LinkListenerTransport = { LANLinkTransport(identity: $0) }
    ) {
        self.application = application
        self.bridge = bridge
        self.ask = ask
        self.transport = transport
        mover = OhmChatMover(
            application: application,
            link: .init(
                sendPiece: { piece, mac in
                    try await bridge.call(mac, retryOnTransportError: true) { try await $0.sendPiece(piece) }
                },
                takeChat: { arrival, mac in try await bridge.call(mac) { try await $0.takeChat(arrival) } }),
            ask: ask)
        screenShare = OhmScreenShareHost(application: application, bridge: bridge)
        takeover = OhmTakeoverHost(application: application, bridge: bridge, ask: ask)
        bridge.notificationPeers = { [weak self] in self?.notificationPeers() ?? [] }
        bridge.notifyPeer = { [weak self] in await self?.notify($0, on: $1) ?? false }
        bridge.dismissPeers = { [weak self] in await self?.dismiss($0) }
        bridge.attachedTabs = { [unowned application] in await Self.attachedTabs(of: $0, in: application) }
    }

    // MARK: - Actions - Hosting

    func start() async throws {
        guard !isHosting else { return }
        let server: DeviceLinkHostServer
        if let existing = self.server {
            server = existing
        } else {
            server = await makeServer()
            self.server = server
        }
        startEventBroadcaster(for: server)
        installEventForwarder()
        await server.startHosting()
        listeningPort = await server.waitUntilListeningPortReady(timeout: .seconds(2))
        isHosting = true
        // It ends itself while nothing is hosted, so a device that connects before now must not start it.
        announceChats(on: server)
        bridge.ownRoutes = { [weak self] in await self?.currentHostRoutes() ?? [] }
    }

    private func currentHostRoutes() async -> [OhmCore.LinkRoute] {
        guard isHosting else { return [] }
        return await TailscaleRouteDetector.buildHostRoutes(
            serviceName: await bridge.identity().name, port: listeningPort)
    }

    func stop() async {
        isHosting = false
        bridge.ownRoutes = nil
        listeningPort = nil
        accessApprovals.dismissAll()
        pendingAccessRequests.removeAll()
        screenShare.end(.hostStopped)
        delegation.cancelAll()
        await takeover.stopAll(reason: .hostStopped)
        for client in remoteBrowserClients.values { client.end() }
        remoteBrowserClients.removeAll()
        for entry in inFlightDetails.values { entry.task.cancel() }
        inFlightDetails.removeAll()
        let encoder = detailEncoder
        Task { await encoder.clear() }
        stopStream(&eventContinuation, &eventBroadcastTask)
        stopStream(&chatsContinuation, &chatsTask)
        for report in reports.values { ended(report.peer.sessionID, on: report.peer.peerID) }
        await server?.stopHosting()
    }

    func beginPairing(access: BrowserDeviceLinkAccess = .askAndTabs) async -> BrowserDeviceInvite? {
        guard let server else { return nil }
        let identity = await bridge.identity()
        let port = await server.waitUntilListeningPortReady(timeout: .seconds(2)) ?? listeningPort
        listeningPort = port
        let routes = await TailscaleRouteDetector.buildHostRoutes(serviceName: identity.name, port: port)
        let invite = await server.startPairingCeremony(
            routes: routes, grantedScope: OhmDeviceLinkBridge.scope(for: access))
        return invite.toUniversalURL().map { BrowserDeviceInvite(url: $0, expiresAt: invite.expiresAt) }
    }

    func broadcastSyncChanged() async { await server?.broadcastSyncChanged() }
    func revoke(_ id: UUID) async {
        for (sessionID, client) in remoteBrowserClients where client.peerID == id { endRemoteBrowserClient(sessionID) }
        delegation.handlePeerRevoked(peerID: id)
        if let session = reports[id]?.peer.sessionID { ended(session, on: id) }
        ask()?.setViewedThreads([], onDevice: id)
        await server?.revokePeer(id: id)
    }
    func setAccess(_ access: BrowserDeviceLinkAccess, for id: UUID) async {
        await server?.updatePeerScope(id: id, scope: OhmDeviceLinkBridge.scope(for: access))
    }
    func setRemoteTakeover(_ allowed: Bool, for id: UUID) async {
        await server?.updatePeerTakeoverPermission(id: id, allowed: allowed)
    }

    private func startEventBroadcaster(for server: DeviceLinkHostServer) {
        stopStream(&eventContinuation, &eventBroadcastTask)
        let (stream, continuation) = AsyncStream<(threadID: UUID, event: LinkStreamEvent)>.makeStream(
            bufferingPolicy: .bufferingNewest(256))
        eventContinuation = continuation
        eventBroadcastTask = Task { [weak self] in
            for await item in stream {
                guard !Task.isCancelled else { break }
                guard let self, self.isHosting, self.shareableThread(item.threadID) != nil else { continue }
                await server.broadcastEvent(item.event, requiredScope: .approve)
            }
        }
    }

    /// Tells connected devices whenever what they would list changed, coalescing bursts.
    private func announceChats(on server: DeviceLinkHostServer) {
        stopStream(&chatsContinuation, &chatsTask)
        let (changes, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        chatsContinuation = continuation
        if !connected.isEmpty { continuation.yield() }
        chatsTask = Task { [weak self] in
            var told: RemoteChatList?
            var memoryRevision: UInt64?
            var visibleSpaces: [UUID: String]?
            for await _ in changes {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { break }
                guard !Task.isCancelled, let self, self.isHosting else { break }
                guard !self.connected.isEmpty else {
                    told = nil
                    visibleSpaces = nil
                    continue
                }
                let (chats, revision, spaces) = withObservationTracking {
                    (self.chats(), self.bridge.localMemoryStore?.revision, self.visibleMemorySpaces())
                } onChange: {
                    continuation.yield()
                }
                if visibleSpaces != nil && (revision != memoryRevision || spaces != visibleSpaces) {
                    let event = LinkStreamEvent(
                        capability: MemoryLinkCapability.capabilityID, sessionID: UUID(), kind: "changed")
                    await server.broadcastEvent(event, requiredScope: .approve)
                }
                memoryRevision = revision
                visibleSpaces = spaces
                let normalized = chats.normalizedForChangeBroadcast()
                guard normalized != told else { continue }
                told = normalized
                await server.broadcastChatsChanged()
            }
        }
    }

    private func stopStream<T>(_ continuation: inout AsyncStream<T>.Continuation?, _ task: inout Task<Void, Never>?) {
        continuation?.finish()
        continuation = nil
        task?.cancel()
        task = nil
    }

    private func makeServer() async -> DeviceLinkHostServer {
        let identity = await bridge.identity()
        let server = DeviceLinkHostServer(
            identity: identity, transport: transport(identity),
            lookupPeer: { [weak self] in await self?.bridge.device(fingerprint: $0) },
            onPeerPaired: { [weak self] device in
                await MainActor.run {
                    self?.bridge.remember(device)
                    self?.bridge.onLink?()
                }
            },
            onPeerLeft: { [weak self] in await self?.view(nil, on: $0) },
            onTakeoverRevoked: { [weak self] fp, sid, pid in
                await self?.takeover.handleSessionEnded(fingerprint: fp, sessionID: sid, peerID: pid)
            },
            onSessionEnded: { [weak self] fp, sid, pid in
                await self?.ended(sid, on: pid)
                await self?.delegation.handleSessionEnded(sessionID: sid, peerID: pid)
                await self?.endRemoteBrowserClient(sid)
                await self?.screenShare.handleSessionEnded(fingerprint: fp, sessionID: sid, peerID: pid)
                await self?.takeover.handleSessionEnded(fingerprint: fp, sessionID: sid, peerID: pid)
            },
            onLinkRequest: { [weak self] id, request in await self?.ask(about: request, id: id) },
            onConnectionsChange: { [weak self] in await self?.follow($0) })
        await server.register(
            TabsLinkCapability(
                fetchShareableTabs: { [weak self] in
                    guard let self else { return [] }
                    return await Self.shareableTabs(
                        in: self.application.browser, spaceAccess: self.application.spaceAccess)
                },
                onReceiveSharedTab: { [weak self] req, _ in await self?.open(req.urlString) ?? false }))
        await server.register(
            BrowserToolsLinkCapability(
                isTargetRestricted: { [weak self] request in
                    await self?.isRemoteBrowserTargetRestricted(request) ?? true
                },
                onInvoke: { [weak self] request, peer in
                    guard let self else {
                        return BrowserToolReply(
                            isError: true, contentJSON: OhmJSON.string(["error": "Ohm is unavailable on this Mac."]))
                    }
                    return await self.invokeRemoteBrowserTool(request, peer: peer)
                }))
        let providerSettings = LocalProviderSettingsService()
        let titles = ChatTitleWriter(settings: providerSettings)
        await server.register(
            AgentRelayCapability(
                onListChatSessions: { [weak self] in
                    await self?.readFolderFacts()
                    return await self?.chats() ?? RemoteChatList([])
                },
                onFetchChatSession: { [weak self] in await self?.detail($0) },
                onFetchChatSessionRequest: { [weak self] in await self?.detail($0) },
                onFetchStepWork: { [weak self] in await self?.work($0) },
                onFetchFile: { [weak self] request in
                    let (request, allowed) = await self?.shownFiles(for: request) ?? (request, nil)
                    return await Task.detached {
                        LinkedFileReader.piece(
                            for: request, shown: allowed?.files, workspacePath: allowed?.workspacePath)
                    }.value
                },
                onSendChatMessage: { [weak self] req, peer in await self?.receive(req, from: peer) },
                onStopChatSession: { [weak self] id, turnID, _ in await self?.stop(id, turnID: turnID) ?? false },
                onRevokeLease: { [weak self] id, _ in
                    await self?.shareableThread(id)?.ask.revokeLeaseFromRemote(id) ?? false
                },
                onRestoreLease: { [weak self] id, _ in
                    await self?.shareableThread(id)?.ask.restoreLeaseFromRemote(id) ?? false
                },
                onChangeChat: { [weak self] id, change in
                    guard let (ask, _) = await self?.shareableThread(id) else { return false }
                    await ask.apply(change, to: id)
                    return true
                },
                onChangeFolder: { [weak self] path, settings in await self?.changeFolder(path, settings) ?? false },
                onBrowseFolders: { await OhmWorkspaceService().browse($0) },
                onMoveChat: { [weak self] req, peer in await self?.moveChat(req, for: peer.peerID) },
                onTakePiece: { OhmChatMover.take($0) },
                onTakeChat: { [weak self] in await self?.mover.take($0) },
                onHearRoutes: { [weak self] routes, peer in await self?.bridge.learn(routes, of: peer.peerID) },
                onProvideRoutes: { [weak self] in await self?.currentHostRoutes() ?? [] },
                onPresence: { [weak self] report, peer in await self?.receive(report, from: peer) },
                onReceipt: { [weak self] receipt, peer in await self?.acknowledge(receipt, from: peer) },
                onViewChat: { [weak self] id, peer in await self?.view(id, on: peer.peerID) },
                onFetchProviderSettings: { [weak self] forceRefresh in
                    guard let self,
                        await MainActor.run(body: { OhmAIFeatures.shared.isEnabled && self.ask() != nil })
                    else { return RemoteProviderSettingsSnapshot(isRefreshing: false) }
                    let snapshot = await Task.detached(priority: .userInitiated) {
                        providerSettings.latestSnapshot(forceRefresh: forceRefresh).redactedForRemote()
                    }.value
                    return snapshot.with(await self.permissions()).with(hostLoad: await self.currentHostLoad())
                },
                onUpdateProviderSettings: { [weak self] patch, peer in
                    guard let self,
                        peer.effectiveScope >= .approve,
                        await MainActor.run(body: { OhmAIFeatures.shared.isEnabled && self.ask() != nil })
                    else { return nil }
                    return await self.updateProviderSettings(patch, using: providerSettings)
                },
                onWriteTitle: { [weak self] request in
                    guard let self,
                        await MainActor.run(body: { OhmAIFeatures.shared.isEnabled && self.ask() != nil }),
                        request.providerID != FoundationModelsHarness.providerID
                    else { return nil }
                    guard let title = await titles.title(for: request) else { return nil }
                    if let sessionID = request.sessionID {
                        await self.shareableThread(sessionID)?.ask.adoptTitle(title, for: sessionID)
                    }
                    return title
                },
                onPrepareDelegatedRepo: { [weak self] req, peer in
                    guard let self else {
                        return DelegatedRepoSyncResponse(status: .refused, message: "Host is unavailable.")
                    }
                    return await self.prepareDelegatedRepo(req, from: peer)
                },
                onUploadDelegatedChunk: { [weak self] chunk, peer in
                    await self?.receiveDelegatedBundleChunk(chunk, from: peer)
                },
                onExportDelegatedResult: { [weak self] req, peer in
                    guard let self else {
                        return DelegatedResultExportResponse(status: .refused, message: "Host is unavailable.")
                    }
                    return await self.exportDelegatedResult(req, from: peer)
                },
                onFetchDelegatedChunk: { [weak self] req, peer in
                    await self?.fetchDelegatedResultChunk(req, from: peer)
                },
                onRequestAskAccess: { [weak self] peer in
                    guard let self else {
                        return .init(
                            approved: false, grantedScope: peer.effectiveScope, message: "Host is unavailable.")
                    }
                    return await self.requestAskAccess(from: peer)
                },
                onRunRemoteAsk: { [weak self] req, _ in
                    await self?.run(req) ?? .init(accepted: false, threadLabel: "", summary: "Agents are unavailable")
                }))
        await server.register(
            MemoryLinkCapability(
                perform: { [weak self] request, peer in
                    guard let self else { throw CancellationError() }
                    return try await self.serveMemory(request, peer: peer)
                },
                manage: { [weak self] request, peer in
                    guard let self else { throw CancellationError() }
                    return try await self.manageMemory(request, peer: peer)
                }))
        await server.register(
            ApprovalsLinkCapability(
                onDecision: { [weak self] dec, _ in await self?.answer(dec) ?? false },
                onAnswer: { [weak self] in await self?.answer($0) ?? false }))
        await server.register(takeover.attach(server: server))
        await server.register(screenShare.attach(server: server))
        if let engine = bridge.syncEngine { await server.register(SyncLinkCapability(engine: engine)) }
        return server
    }

    private func updateProviderSettings(
        _ patch: RemoteProviderSettingsPatch, using providerSettings: LocalProviderSettingsService
    ) async -> RemoteProviderSettingsSnapshot? {
        let localOnlyFields = patch.localOnlyRemoteFields
        guard localOnlyFields.isEmpty else {
            Self.logger.warning(
                "Rejected remote provider settings patch with host-local fields: \(localOnlyFields.joined(separator: ", "), privacy: .public)"
            )
            return nil
        }
        guard applyPermissions(in: patch) else { return nil }
        let updated: RemoteProviderSettingsSnapshot
        do {
            updated = try await Task.detached(priority: .userInitiated) {
                try providerSettings.applyOrThrow(patch.withoutPermissions)
            }.value
        } catch {
            Self.logger.error(
                "Failed to persist remote provider settings patch: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        if let providerID = patch.providerID, patch.affectsRuntime {
            ProviderAuthController.recordCredentialChange(for: providerID)
            HarnessDiscovery.invalidateCache()
        }
        if let store = ask() { Task { await store.refreshProviders() } }
        return updated.redactedForRemote().with(permissions())
    }

    private func follow(_ connected: Set<UUID>) {
        let arrived = connected.subtracting(self.connected)
        let wasEmpty = self.connected.isEmpty
        self.connected = connected
        if wasEmpty && !connected.isEmpty { chatsContinuation?.yield() }
        bridge.onChange?()
        for id in arrived { Task { await bridge.reach(id) } }
    }

    private func ask(about request: DeviceLinkRequest?, id: UUID) {
        guard let request else { return linkRequestPanel.close(id) }
        linkRequestPanel.show(request) { [weak self] connects in
            Task { await self?.server?.answerLinkRequest(id, connects: connects) }
        }
    }

    // MARK: - Actions - Memory

    private func memorySpaces(for peer: PeerContext) async throws -> [UUID: String] {
        guard ask() != nil, peer.effectiveScope >= .approve,
            await server?.isSessionCurrent(fingerprint: peer.publicKeyFingerprint, sessionID: peer.sessionID) == true,
            let device = bridge.device(fingerprint: peer.publicKeyFingerprint), device.id == peer.peerID,
            device.grantedScope >= .approve
        else { throw CancellationError() }
        return visibleMemorySpaces(canApprove: device.grantedScope >= .approve)
    }

    private func visibleMemorySpaces(canApprove: Bool = true) -> [UUID: String] {
        var spaces: [UUID: String] = [:]
        for workspace in application.browser.core.state.workspaces.values {
            for space in workspace.spaces.models
            where MemoryLinkVisibility().permits(
                canApprove: canApprove, known: workspace.kind.keepsAppPreferences,
                privateSpace: workspace.kind.isPrivate, locked: application.spaceAccess.isLocked(space))
            {
                spaces[space.id] = space.settings.name
            }
        }
        return spaces
    }

    private func manageMemory(_ request: MemoryManagementRequest, peer: PeerContext) async throws -> Data {
        let spaces = try await memorySpaces(for: peer)
        guard let backend = bridge.localMemory, request.spaceID.map({ spaces[$0] != nil }) ?? true
        else { throw CancellationError() }
        let access = BrowserMemoryAccess(spaceID: request.spaceID, isPrivate: false, isRemote: true)
        let result = try await backend.manageMemory(request.action, for: access) {
            guard try await self.memorySpaces(for: peer) == spaces else { throw CancellationError() }
        }
        guard try await memorySpaces(for: peer) == spaces else { throw CancellationError() }
        return try DeviceLinkCodec.encode(result)
    }

    private func serveMemory(_ request: MemoryLinkRequest, peer: PeerContext) async throws -> Data {
        let spaces = try await memorySpaces(for: peer)
        let data = try await bridge.serveMemory(request, spaces: spaces)
        // The vault suspends for disk access. A lock or revocation during that time
        // must also withhold the reply.
        guard try await memorySpaces(for: peer) == spaces else { throw CancellationError() }
        return data
    }

    // MARK: - Actions - Tabs

    private static func forEachShareableSpace(
        in core: OhmKernel, spaceAccess: BrowserSpaceAccessController, _ body: (SpaceModel) -> Void
    ) {
        for ws in core.state.workspaces.values where ws.kind.keepsAppPreferences && !ws.kind.isPrivate {
            for space in ws.spaces.models where !spaceAccess.isLocked(space) { body(space) }
        }
    }

    private static func webLink(for tab: TabStateModel, in core: OhmKernel) -> URL? {
        tab.url.flatMap { webLink(for: $0, title: tab.displayTitle, in: core) }
    }

    private static func webLink(for address: String, title: String? = nil, in core: OhmKernel) -> URL? {
        guard let url = URL(string: address), url.webScheme != nil else { return nil }
        return core.linkToCopy(url, title: title).url
    }

    static func shareableTabs(
        in browser: BrowserStore, spaceAccess: BrowserSpaceAccessController
    ) -> [OhmCore.ShareableTab] {
        let shown = browser.shownSpace.flatMap { browser.selectedTabID(in: $0.id) }
        var tabs: [OhmCore.ShareableTab] = []
        forEachShareableSpace(in: browser.core, spaceAccess: spaceAccess) { space in
            for tab in space.tabs.models where tab.nativeView == nil && tab.placement.isPersons {
                guard let copiedURL = webLink(for: tab, in: browser.core),
                    let item = OhmCore.ShareableTab.validated(
                        id: tab.id, spaceName: space.settings.name, title: tab.displayTitle,
                        urlString: copiedURL.absoluteString, isPrivateSpace: false,
                        isActive: tab.id == shown, lastActiveAt: tab.lastActivatedAt)
                else { continue }
                tabs.append(item)
            }
        }
        return tabs
    }

    static func receiveSharedTab(
        _ address: String, in browser: BrowserStore, spaceAccess: BrowserSpaceAccessController
    ) -> Bool {
        guard let url = URL(string: address), let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https", !browser.isPrivateBrowsing, !browser.workspaceKind.isPrivate,
            let target = browser.shownSpace, !spaceAccess.isLocked(target),
            isShareableSpace(target.id, in: browser.core, spaceAccess: spaceAccess)
        else { return false }
        return browser.openNewTab(url: url, in: target.id) != nil
    }

    private func open(_ address: String) -> Bool {
        guard Self.receiveSharedTab(address, in: application.browser, spaceAccess: application.spaceAccess) else {
            return false
        }
        NSApp.activate()
        return true
    }

    /// The open web tabs `page` names, for a chat on another Mac, with what the loaded ones say now. Tabs of Private and
    /// locked Spaces stay out, also when their Space locks while they are read.
    static func attachedTabs(
        of page: BrowserAskPageContext, in application: BrowserMacApplication
    ) async -> [RemoteChatAttachedTab] {
        var ids: [UUID] = []
        for id in [page.tabID].compactMap(\.self) + page.tabs.map(\.id) where !ids.contains(id) { ids.append(id) }
        var tabs: [RemoteChatAttachedTab] = []
        let deadline = ContinuousClock.now + excerptTimeout
        for id in ids.prefix(RemoteChatAttachedTab.maxTabs) {
            guard let offered = offeredTab(id, in: application) else { continue }
            let excerpt = ContinuousClock.now < deadline ? await excerpt(of: id, in: application) : nil
            guard let still = offeredTab(id, in: application) else { continue }
            // Text of a page it left while it was read would go under the wrong address.
            let isSame = still.url == offered.url
            if let tab = RemoteChatAttachedTab(
                tabID: id, url: still.url, title: still.title, excerpt: isSame ? excerpt : nil)
            {
                tabs.append(tab)
            }
        }
        return RemoteChatAttachedTab.bounded(tabs.filter { offeredTab($0.tabID, in: application) != nil })
    }

    private static func offeredTab(
        _ id: UUID, in application: BrowserMacApplication
    ) -> (url: String, title: String)? {
        let core = application.browser.core
        for workspace in core.state.workspaces.values {
            for space in workspace.spaces.models {
                guard let tab = space.tabs.model(id) else { continue }
                let link = webLink(for: tab, in: core)
                guard let link,
                    AttachedTabGate().offers(
                        isWeb: OhmOhmBrowserBridge.showsWebPage(tab), known: workspace.kind.keepsAppPreferences,
                        privateSpace: workspace.kind.isPrivate, locked: application.spaceAccess.isLocked(space))
                else { return nil }
                return (link.absoluteString, tab.displayTitle)
            }
        }
        return nil
    }

    /// What the loaded page of tab `id` says now, without its secrets. It neither loads, shows nor holds the page.
    private static func excerpt(of id: UUID, in application: BrowserMacApplication) async -> String? {
        guard let page = application.pages.residentPage(ofTab: id), !page.isPrivateBrowsing else { return nil }
        let document = page.committedNavigationCount
        let scripts = OhmEnginePageScripts(page: page.enginePage, timeout: excerptTimeout)
        guard
            let text = await OhmPageProbeExecutor(page: scripts).attachedExcerpt(
                maxChars: RemoteChatAttachedTab.maxExcerptBytes),
            document == page.committedNavigationCount
        else { return nil }
        return MemoryRiskScanner.scrubSecrets(
            SecretRedactor.redact(text, knownSecrets: application.vault.recentSecrets(forTab: id))
        ).scrubbed
    }

    /// The tabs a message brought from the linked device at the other end of its authenticated link.
    static func peerTabs(_ tabs: [RemoteChatAttachedTab]?, from peer: PeerContext?) -> [BrowserAskPeerTab] {
        guard let tabs, let peer,
            AttachedTabGate().accepts(linked: true, canApprove: peer.effectiveScope >= .approve)
        else { return [] }
        let isLive = AttachedTabGate().reaches(
            linked: true, isMac: peer.peerKind.isMac, canApprove: peer.effectiveScope >= .approve)
        return RemoteChatAttachedTab.bounded(tabs).map {
            BrowserAskPeerTab(
                id: $0.tabID, address: $0.url, title: $0.title, macID: peer.peerID, macName: peer.peerName,
                isLive: isLive, excerpt: $0.excerpt)
        }
    }

    // MARK: - Actions - Remote Browser Tools

    private static let noLongerAllowed = BrowserToolReply(
        isError: true,
        contentJSON: OhmJSON.string(["error": "This device is no longer allowed to do that on this Mac."]))

    private func remoteBrowserClient(for peer: PeerContext) -> RemoteBrowserClient {
        if let existing = remoteBrowserClients[peer.sessionID] { return existing }
        let bridge = OhmOhmBrowserBridge(
            application: application,
            agentName: peer.peerName,
            agentClient: "ohm-device-link",
            agentID: peer.peerID,
            keepsBackgroundAgentTabs: true)
        let dispatcher = AgentToolDispatcher(
            bridge: bridge,
            allowedToolNames: BrowserToolsLinkCapability.allowedTools,
            remote: AgentRemoteServing(linkToShare: { [weak self] in await self?.sharedAddress(of: $0) }))
        let client = RemoteBrowserClient(peerID: peer.peerID, bridge: bridge, dispatcher: dispatcher)
        remoteBrowserClients[peer.sessionID] = client
        return client
    }

    private func sharedAddress(of address: String) -> String? {
        Self.webLink(for: address, in: application.browser.core)?.absoluteString
    }

    private func endRemoteBrowserClient(_ sessionID: UUID) {
        remoteBrowserClients.removeValue(forKey: sessionID)?.end()
    }

    /// Whether `peer`'s session is still the one connected, and its device still has `scope`.
    private func serves(_ peer: PeerContext, at scope: DeviceLinkScope) async -> Bool {
        guard let device = bridge.device(fingerprint: peer.publicKeyFingerprint), device.id == peer.peerID,
            device.grantedScope >= scope, remoteBrowserClients[peer.sessionID] != nil
        else { return false }
        return await server?.isSessionCurrent(fingerprint: peer.publicKeyFingerprint, sessionID: peer.sessionID)
            ?? false
    }

    /// Whether `id`, a tab's ID or the start of one, names only tabs in Private or locked Spaces.
    static func isRestricted(
        tab id: String, in core: OhmKernel, spaceAccess: BrowserSpaceAccessController
    ) -> Bool {
        let start = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard start.count >= 6 else { return false }
        var isNamed = false
        for ws in core.state.workspaces.values {
            for space in ws.spaces.models
            where space.tabs.models.contains(where: { $0.id.uuidString.lowercased().hasPrefix(start) }) {
                guard !ws.kind.keepsAppPreferences || ws.kind.isPrivate || spaceAccess.isLocked(space) else {
                    return false
                }
                isNamed = true
            }
        }
        return isNamed
    }

    private func isRemoteBrowserTargetRestricted(_ request: BrowserToolRequest) -> Bool {
        let targets = request.targetTabIDs
        guard targets.isEmpty else {
            return targets.contains {
                Self.isRestricted(tab: $0, in: application.browser.core, spaceAccess: application.spaceAccess)
            }
        }
        if request.tool == "browser_tabs" { return false }
        guard application.stackedWindowIDs.first != application.privatePages.windowID else { return true }
        let browser =
            application.normalWindowModels().first?.browser
            ?? (application.browser.isPrivateBrowsing ? nil : application.browser)
        guard let browser, !browser.isPrivateBrowsing, !browser.workspaceKind.isPrivate else { return true }
        if let shown = browser.shownSpace, application.spaceAccess.isLocked(shown) { return true }
        return false
    }

    private func invokeRemoteBrowserTool(
        _ request: BrowserToolRequest, peer: PeerContext
    ) async -> BrowserToolReply {
        guard BrowserToolsLinkCapability.allowedTools.contains(request.tool) else {
            return BrowserToolReply(
                isError: true,
                contentJSON: OhmJSON.string(["error": "Tool '\(request.tool)' is not allowed over Device Link."]))
        }
        let required = BrowserToolsLinkCapability.minimumScope(for: request.tool)
        guard peer.effectiveScope >= required else {
            return BrowserToolReply(
                isError: true,
                contentJSON: OhmJSON.string([
                    "error": DeviceLinkError.unauthorizedScope(required: required, granted: peer.effectiveScope)
                        .localizedDescription
                ]))
        }
        guard !isRemoteBrowserTargetRestricted(request) else {
            return BrowserToolReply(
                isError: true,
                contentJSON: OhmJSON.string(["error": BrowserToolsLinkCapability.restrictedSpaceMessage]))
        }
        let client = remoteBrowserClient(for: peer)
        // The session may have ended while its call was on the way here.
        guard await serves(peer, at: required) else {
            endRemoteBrowserClient(peer.sessionID)
            return Self.noLongerAllowed
        }
        let hostDial = OhmAskTrust.saved.dial
        let effectiveDial: TrustDialMode = peer.effectiveScope >= .approve ? hostDial : .look
        let policy = AgentPolicyContext(
            isPrivateSpace: false,
            trustDialMode: effectiveDial,
            approvalHandler: { [weak self] approval in
                guard let self else { return false }
                return await self.ownerAllows(
                    [approval.actionSummary, approval.reason].compactMap(\.self).joined(separator: "\n\n"),
                    for: peer.peerName)
            },
            permissions: { [weak self] in
                // Asked again right before anything changes.
                let isAllowed = await self?.serves(peer, at: .approve) ?? false
                return AgentPermissions(mode: isAllowed ? await MainActor.run { OhmAskTrust.saved.dial } : .look)
            })
        let result = await client.dispatch(
            AgentToolCall(name: request.tool, argumentsJSON: request.argumentsJSON),
            context: policy)
        guard await serves(peer, at: required) else { return Self.noLongerAllowed }
        return BrowserToolReply(isError: result.isError, contentJSON: result.contentJSON)
    }

    // MARK: - Actions - Ask

    static func isShareableSpace(
        _ spaceID: UUID, in core: OhmKernel, spaceAccess: BrowserSpaceAccessController
    ) -> Bool {
        for ws in core.state.workspaces.values {
            guard let space = ws.spaces.models.first(where: { $0.id == spaceID }) else { continue }
            return ws.kind.keepsAppPreferences && !ws.kind.isPrivate && !spaceAccess.isLocked(space)
        }
        return false
    }

    /// Whether Space `id` was deleted. Before any is loaded none is, as one that isn't there yet may be locked.
    private static func isGone(_ id: UUID, in core: OhmKernel) -> Bool {
        core.state.workspaces.values.contains { $0.kind.keepsAppPreferences && !$0.spaces.models.isEmpty }
            && core.state.space(id) == nil
    }

    /// Whether `thread` may show on linked devices. One that runs elsewhere may only while this Mac passes it on, and
    /// its files never do.
    static func isShareableThread(
        _ thread: BrowserAskThread, in core: OhmKernel, spaceAccess: BrowserSpaceAccessController,
        isPassedOn: Bool = false
    ) -> Bool {
        guard thread.hostDeviceID == nil || isPassedOn else { return false }
        // A page whose Space isn't known may be a locked one's. A Space that is gone locks nothing.
        return thread.touchedSpaceIDs { core.state.spaceID(forTab: $0) }.allSatisfy {
            $0.map { isGone($0, in: core) || isShareableSpace($0, in: core, spaceAccess: spaceAccess) } ?? false
        }
    }

    static func takesUnlocking(_ thread: BrowserAskThread, in core: OhmKernel) -> Bool {
        thread.touchedSpaceIDs { core.state.spaceID(forTab: $0) }.contains {
            $0.map { !isGone($0, in: core) && core.state.space($0)?.settings.requiresAuthentication != false } ?? true
        }
    }

    func isShareableThread(_ thread: BrowserAskThread) -> Bool {
        Self.isShareableThread(
            thread, in: application.browser.core, spaceAccess: application.spaceAccess,
            isPassedOn: ask()?.passesOn(thread) == true)
    }

    private func shareableThread(_ id: UUID) -> (ask: AskSessionStore, thread: BrowserAskThread)? {
        guard let ask = ask(), let thread = ask.thread(id), isShareableThread(thread) else { return nil }
        return (ask, thread)
    }

    private func installEventForwarder() {
        guard let store = ask(), store.onTurnEvent == nil else { return }
        store.onTurnEvent = { [weak self] threadID, turnID, event in
            guard let self, self.isHosting, let continuation = self.eventContinuation,
                let (_, thread) = self.shareableThread(threadID),
                let wire = Self.streamEvent(from: Self.linkingPlaces(in: event, of: turnID, thread))
            else { return }
            let sequence = self.nextSequence(for: threadID, turnID: turnID, event: wire)
            guard let frame = try? wire.toLinkEvent(sessionID: threadID, turnID: turnID.uuidString, sequence: sequence)
            else { return }
            continuation.yield((threadID: threadID, event: frame))
        }
    }

    private func nextSequence(for threadID: UUID, turnID: UUID, event: RemoteAgentStreamEvent) -> Int {
        let previous = streamSequenceByThread[threadID]
        if previous == nil, !streamSequenceByThread.isEmpty, let store = ask() {
            let liveThreadIDs = Set(store.threads.map(\.id))
            streamSequenceByThread = streamSequenceByThread.filter { liveThreadIDs.contains($0.key) }
        }
        let next = previous?.turnID == turnID ? (previous?.sequence ?? 0) + 1 : 1
        switch event {
        case .completed, .failed, .stopped: streamSequenceByThread.removeValue(forKey: threadID)
        default: streamSequenceByThread[threadID] = (turnID: turnID, sequence: next)
        }
        return next
    }

    private static func linkingPlaces(in event: BrowserAskEvent, of turnID: UUID, _ thread: BrowserAskThread)
        -> BrowserAskEvent
    {
        guard case .completed(let text?) = event, let turn = thread.turns.first(where: { $0.id == turnID }) else {
            return event
        }
        return .completed(turn.linkingPlaces(in: text))
    }

    static func streamEvent(from event: BrowserAskEvent) -> RemoteAgentStreamEvent? {
        switch event {
        case .textDelta(let chunk): return .textDelta(chunk)
        case .reasoningDelta(let chunk): return .reasoningDelta(chunk)
        case .modelResolved(let label): return .modelResolved(label)
        case .stepStarted(let id, let toolName): return .toolCallStarted(id: id, toolName: toolName)
        case .stepDetail(let id, let detail, let kind, let intent):
            guard detail?.isEmpty == false || intent != nil else { return nil }
            return .toolCallDetail(id: id, detail: detail ?? "", kind: kind?.rawValue, intent: intent)
        case .stepFinished(let id, let isError, _): return .toolCallFinished(id: id, isError: isError)
        case .stepWork(let id, let work): return shared(work).map { .toolCallWork(id: id, $0) }
        case .stepOutput(let id, let chunk): return .toolCallOutput(id: id, String(chunk.suffix(200_000)))
        case .approval(let approval): return .approvalRequired(Self.approval(approval))
        case .completed(let finalText):
            return .completed(finalText: finalText.flatMap { $0.utf8.count > 256_000 ? nil : $0 })
        case .failed(let message): return .failed(message: message)
        case .stopped: return .stopped
        case .previewTabs, .leftToPerson, .reply, .workSynced, .approvalResolved, .approvalExpired, .approvalsSynced,
            .questionSynced,
            .acknowledged, .actionReceiptsSynced, .workspacePathSynced, .spaceSynced, .workspaceBound, .signInUsed,
            .memoryUsed, .pageRead,
            .remoteSession, .steeredLive, .offloadUnavailable, .lost:
            return nil
        }
    }

    func chats() -> RemoteChatList {
        var spaceIDs: [UUID] = []
        Self.forEachShareableSpace(in: application.browser.core, spaceAccess: application.spaceAccess) {
            spaceIDs.append($0.id)
        }
        let store = ask()
        var folderPaths = Set<String>()
        var chats: [RemoteChatSessionSummary] = []
        var activeShareableTurns = 0
        for thread in store?.threads ?? []
        // One rewound to its start stays listed, so that the devices with a copy of it drop its turns and not the chat.
        where (thread.hasTurns || !thread.rewoundTurnIDs.isEmpty)
            && (thread.hostDeviceID == nil || store?.passesOn(thread) == true)
        {
            if thread.isEphemeralOffload {
                if thread.hostDeviceID == nil, thread.isRunning { activeShareableTurns += 1 }
                continue
            }
            if store?.touchesPrivateSpace(thread) == true { continue }
            guard isShareableThread(thread) else {
                var withheld = RemoteChatSessionSummary(id: thread.id, title: "", spaceName: "", preview: "")
                withheld.updatedAt = .distantPast
                withheld.isWithheld = true
                chats.append(withheld)
                continue
            }
            if thread.hostDeviceID == nil {
                if thread.isRunning { activeShareableTurns += 1 }
                if thread.delegatedWorktreePath == nil,
                    let path = thread.workspacePath,
                    !DelegatedRepoHost.isManagedWorktreePath(path)
                {
                    folderPaths.insert(path)
                }
            }
            chats.append(summary(thread))
        }
        var list = RemoteChatList(chats, isComplete: true, spaceIDs: spaceIDs.sorted { $0.uuidString < $1.uuidString })
        if store != nil {
            list.notificationRoutingVersion = 1
            list.delegationVersion = RemoteChatDelegation.version
            list.delegatedGitVersion = DelegatedGitWire.version
            list.handoffContextVersion = 1
            list.deltaSyncVersion = 1
        }
        list.hostLoad = currentHostLoad(activeTurns: activeShareableTurns)
        if let store {
            list.folders = folderPaths.sorted().map { path in
                let known = store.entry(of: AskFolder(path: path))
                return ChatFolder(
                    path: path, repository: known.repository, webRepository: known.webRepository, icon: known.icon,
                    rules: known.rules, settings: known.settings,
                    rootCommitSHA: known.rootCommitSHA ?? delegation.rootCommitSHA(for: path))
            }
        }
        return list
    }

    /// Reads what the folders of this Mac's chats are checkouts of, which other Macs find their own repositories by.
    private func readFolderFacts() async {
        guard let ask = ask() else { return }
        let used = Set(ask.threads.filter { $0.hostDeviceID == nil }.compactMap(\.workspacePath))
        guard !used.isSubset(of: foldersRead) else { return }
        foldersRead = used
        await ask.readFolders()
        await delegation.cacheRootCommitSHA(for: used.sorted())
    }

    private func changeFolder(_ path: String, _ settings: ChatFolderSettings) -> Bool {
        guard let ask = ask(),
            ask.threads.contains(where: {
                $0.hostDeviceID == nil && $0.workspacePath == path && isShareableThread($0)
            })
        else { return false }
        ask.keep(settings, for: path)
        return true
    }

    private func moveChat(_ request: ChatMoveRequest, for device: UUID) async -> ChatMoveAnswer {
        guard let (ask, thread) = shareableThread(request.sessionID), ask.moves[thread.id] == nil,
            thread.hostDeviceID == nil, !thread.isDelegatedChild,
            !thread.delegatedTasks.contains(where: \.isOpen)
        else {
            return .refused(String(localized: "The chat can’t move now."))
        }
        var request = request
        request.destination = request.destination ?? device
        let mac = ask.hosts.first { $0.id == request.destination }?.name
        ask.moves[thread.id] = .underway(mac ?? String(localized: "another Mac"))
        let answer = await mover.send(request)
        ask.moves[thread.id] = nil
        if case .moved = answer { ask.deleteThread(thread.id) }
        return answer
    }

    /// Sends one of this Mac's own chats, which the person moves here.
    func send(_ request: ChatMoveRequest) async -> ChatMoveAnswer { await mover.send(request) }

    // MARK: - Actions - Notifications

    private func view(_ id: UUID?, on deviceID: UUID) {
        guard reports[deviceID] == nil else { return }
        let session = id.flatMap { shareableThread($0)?.thread.id }
        ask()?.setViewedThreads(Set([session].compactMap(\.self)), onDevice: deviceID)
    }

    private func receive(_ report: DevicePresenceReport, from peer: PeerContext) async {
        guard await server?.isSessionCurrent(fingerprint: peer.publicKeyFingerprint, sessionID: peer.sessionID) == true,
            let store = ask(), report.idleAge >= 0, report.idleAge.isFinite, report.viewedSessions.count <= 128
        else { return }
        if let previous = reports[peer.peerID], previous.peer.sessionID == peer.sessionID,
            previous.state.sequence >= report.sequence
        {
            return
        }
        reports[peer.peerID] = (peer, report, .now)
        let viewing = report.awake && report.unlocked && report.foreground
        let ids: Set<UUID> = viewing ? report.viewedSessions.filter { shareableThread($0) != nil } : []
        store.setViewedThreads(ids, onDevice: peer.peerID, until: Date.now.addingTimeInterval(Self.presenceLifetime))
    }

    private func ended(_ session: UUID, on device: UUID) {
        if reports[device]?.peer.sessionID == session {
            reports[device] = nil
            ask()?.setViewedThreads([], onDevice: device)
        }
        for pending in receipts.values where pending.session == session { pending.result.finish() }
    }

    private func notificationPeers() -> [AgentNotificationRouter.Device] {
        reports.values.compactMap { peer, state, received in
            let elapsed = max(0, -received.timeIntervalSinceNow)
            guard elapsed < Self.presenceLifetime else { return nil }
            return .init(
                id: peer.peerID, isMac: peer.peerKind.isMac, awake: state.awake, unlocked: state.unlocked,
                foreground: state.foreground, idleAge: state.idleAge + elapsed,
                viewed: state.viewedSessions.filter { shareableThread($0) != nil })
        }
    }

    private func acknowledge(_ receipt: AgentNotificationReceipt, from peer: PeerContext) {
        guard let pending = receipts[receipt.eventID], pending.session == peer.sessionID else { return }
        pending.result.yield(receipt.accepted)
        pending.result.finish()
    }

    private func notify(_ run: AgentRun, on device: UUID) async -> Bool {
        guard let server, let peer = reports[device]?.peer, let store = ask(),
            let thread = store.threadMetadata(run.id), thread.hostDeviceID == nil, !store.touchesPrivateSpace(thread),
            let payload = try? JSONEncoder().encode(isShareableThread(thread) ? run : run.redacted)
        else { return false }
        let event = LinkStreamEvent(
            capability: AgentNotificationEvent.capability, sessionID: run.id,
            kind: AgentNotificationEvent.notify.rawValue, payload: payload)
        let (results, reply) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingOldest(1))
        receipts[event.eventID] = (peer.sessionID, reply)
        defer { receipts[event.eventID] = nil }
        guard
            await server.emitUnicastEvent(
                event, toPeerFingerprint: peer.publicKeyFingerprint, sessionID: peer.sessionID,
                requiredScope: AgentNotificationEvent.scope, requiresRemoteTakeover: false)
        else { return false }
        let timeout = Task {
            try? await Task.sleep(for: .seconds(5))
            reply.finish()
        }
        defer { timeout.cancel() }
        for await accepted in results { return accepted }
        return false
    }

    private func dismiss(_ run: AgentRun) async {
        guard let server, let payload = try? JSONEncoder().encode(run.redacted) else { return }
        let event = LinkStreamEvent(
            capability: AgentNotificationEvent.capability, sessionID: run.id,
            kind: AgentNotificationEvent.dismiss.rawValue, payload: payload)
        await server.broadcastEvent(event, requiredScope: AgentNotificationEvent.scope)
    }

    // MARK: - Actions - Chat work

    private func work(_ request: RemoteStepWorkRequest) async -> AgentStepWork? {
        guard let (store, thread) = shareableThread(request.sessionID),
            let step = thread.turns.lazy.flatMap(\.steps).first(where: { $0.workID == request.workID })
        else { return nil }
        return await store.work(of: step, in: thread.id).flatMap(Self.shared)
    }

    /// The files the chat `request` names may show, and `request` for the copy kept of a picture. A device that follows a
    /// running turn knows the picture only by where the agent found it.
    private func shownFiles(
        for request: ChatFileRequest
    ) -> (ChatFileRequest, (files: [String], workspacePath: String?)?) {
        guard let thread = ask()?.thread(request.sessionID),
            let files = Self.shownFiles(
                in: thread, core: application.browser.core, spaceAccess: application.spaceAccess)
        else { return (request, nil) }
        var request = request
        request.path = thread.keptPicture(of: request.path) ?? request.path
        return (request, (files, thread.workspacePath))
    }

    static func shownFiles(
        in thread: BrowserAskThread, core: OhmKernel, spaceAccess: BrowserSpaceAccessController
    ) -> [String]? {
        isShareableThread(thread, in: core, spaceAccess: spaceAccess) ? thread.shareableFiles : nil
    }

    private static func shared(_ work: AgentStepWork) -> AgentStepWork? {
        var shared = work
        shared.page?.tabID = nil
        guard let size = try? DeviceLinkCodec.encode(shared).count, size <= 1_500_000 else { return nil }
        return shared
    }

    private func detail(_ id: UUID) async -> RemoteChatSessionDetail? {
        guard let (_, thread) = shareableThread(id) else { return nil }
        return await encodedDetail(for: thread, requireShareableAfter: true)
    }

    private func detail(_ request: RemoteChatSessionRequest) async -> RemoteChatSessionDetail? {
        guard let (_, thread) = shareableThread(request.sessionID) else { return nil }
        return await encodedDetail(for: thread, requireShareableAfter: true, request: request)
    }

    func encodedDetail(
        for thread: BrowserAskThread, includeLiveSecretPrompts: Bool = true, requireShareableAfter: Bool = false,
        request: RemoteChatSessionRequest? = nil, peer: PeerContext? = nil,
        afterDelta: (@MainActor () async -> Void)? = nil
    ) async -> RemoteChatSessionDetail? {
        // Ask may not have been on yet when hosting began.
        installEventForwarder()
        let turns = thread.turns
        let session = detailSummary(thread, includeLiveSecretPrompts: includeLiveSecretPrompts)
        let key = DetailRequestKey(
            threadID: thread.id,
            session: session,
            turnsPointer: turns.withUnsafeBufferPointer { UnsafeRawPointer($0.baseAddress) },
            turnsCount: turns.count)
        let encoded: SessionDetailEncoder.EncodedDetail
        if let existing = inFlightDetails[thread.id], existing.key == key {
            encoded = await existing.task.value
        } else {
            let token = UUID()
            let encoder = detailEncoder
            let task = Task { await encoder.encodeAll(session: session, turns: turns) }
            inFlightDetails[thread.id] = InFlightDetail(token: token, key: key, turns: turns, task: task)
            encoded = await task.value
            if inFlightDetails[thread.id]?.token == token {
                inFlightDetails.removeValue(forKey: thread.id)
            }
        }
        guard !Task.isCancelled else { return nil }
        let delta = await detailEncoder.delta(from: encoded, request: request)
        if let afterDelta { await afterDelta() }
        if let peer, !(await isPeerSessionCurrent(peer)) { return nil }
        // Recheck cancellation, peer grant, and live Space-lock state after the last suspension before returning content.
        guard !Task.isCancelled else { return nil }
        if let peer, !isPeerDeviceAuthorized(peer) { return nil }
        if requireShareableAfter, shareableThread(thread.id) == nil { return nil }
        return delta
    }

    private func isPeerDeviceAuthorized(_ peer: PeerContext) -> Bool {
        guard let device = bridge.device(fingerprint: peer.publicKeyFingerprint),
            device.id == peer.peerID, device.grantedScope >= .approve
        else { return false }
        return true
    }

    private func isPeerSessionCurrent(_ peer: PeerContext) async -> Bool {
        guard isPeerDeviceAuthorized(peer) else { return false }
        return await server?.isSessionCurrent(
            fingerprint: peer.publicKeyFingerprint, sessionID: peer.sessionID) == true
    }

    private func hasPendingSecret(_ thread: BrowserAskThread, in ask: AskSessionStore?) -> Bool {
        thread.hasPendingSecretPrompt || ask?.pendingSecretPrompts[thread.id] != nil
    }

    /// Runs a message from a linked device. The first one of a chat another device's chat gave a task may take a new
    /// worktree, and where that can't be had, or its folder is gone, it says so instead of working anywhere else.
    private func receive(_ request: RemoteChatSendRequest, from peer: PeerContext) async -> RemoteChatSessionDetail? {
        guard let delegation = request.delegation, let id = request.sessionID, let ask = ask(), ask.thread(id) == nil
        else { return await send(request, from: peer) }
        guard let folder = request.workspacePath else {
            return delegation.usesWorktree
                ? refusal(of: request, message: String(localized: "A worktree needs a folder to make it from."))
                : await send(request, from: peer)
        }
        guard AskSessionStore.isFolder(folder) else {
            return refusal(of: request, message: String(localized: "The folder \(folder) isn’t on this Mac."))
        }
        guard delegation.usesWorktree else { return await send(request, from: peer) }
        let auth = delegatedAuthorizationCheck()
        if let prepared = self.delegation.consumePreparedWorktree(
            for: delegation.delegatedTaskID, peer: peer, expectedBaseCommit: delegation.baseCommit, auth: auth)
        {
            let answer = await send(request, from: peer, worktree: (path: prepared.path, branch: prepared.branch))
            if ask.thread(id) == nil {
                await self.delegation.rollbackPreparedWorktree(prepared, revokeApproval: auth.revokeTemporaryApproval)
            }
            return answer
        }
        if delegation.baseCommit != nil {
            return refusal(
                of: request,
                message: String(
                    localized:
                        "The prepared exact-commit worktree is no longer available. Retry the delegation."
                ))
        }
        let canonicalFolder = AgentWorktreeManager.canonicalPath(folder)
        guard let topLevel = await DelegatedGitTransfer.gitTopLevel(of: canonicalFolder),
            AgentWorktreeManager.isInsideOrEqual(topLevel, root: canonicalFolder),
            isApprovedAndShareableWorkspace(topLevel)
        else {
            return refusal(
                of: request,
                message: String(localized: "The folder \(folder) isn’t authorized on this Mac."))
        }
        let making = worktrees[id] ?? Task { try await ask.createWorktree(for: delegation, in: topLevel) }
        worktrees[id] = making
        defer { worktrees[id] = nil }
        do {
            let worktree = try await making.value
            let answer = await send(request, from: peer, worktree: worktree)
            if ask.thread(id) == nil {
                await AgentWorktreeManager.removeWorktree(
                    at: worktree.path, repoRoot: topLevel, branch: worktree.branch)
            }
            return answer
        } catch {
            return refusal(of: request, message: error.localizedDescription)
        }
    }

    private enum SendPreflight {
        case proceed
        case reply(RemoteChatSessionDetail?)
    }

    func send(
        _ request: RemoteChatSendRequest, from peer: PeerContext? = nil,
        worktree: (path: String, branch: String)? = nil
    ) async -> RemoteChatSessionDetail? {
        if case .reply(let rejected) = preflightSend(request) { return rejected }
        let incomingAttachments = request.attachments ?? []
        let attachments: [BrowserAskAttachment]
        if incomingAttachments.isEmpty {
            attachments = []
        } else {
            guard
                let staged = await Task.detached(
                    priority: .userInitiated,
                    operation: {
                        Self.writeAttachments(incomingAttachments)
                    }
                ).value
            else {
                Self.logger.warning("Rejected remote prompt with invalid attachment payload")
                return nil
            }
            attachments = staged
        }
        var adoptedAttachments = false
        defer { if !adoptedAttachments { Self.removeAttachments(attachments) } }
        guard !Task.isCancelled else { return nil }
        // Re-check live peer scope, authorization, duplicate turn, secret prompt, and Space-lock state after staging off-main.
        if let peer, !(await isPeerSessionCurrent(peer)) {
            return nil
        }
        if case .reply(let outcome) = preflightSend(request) { return outcome }
        let core = application.browser.core
        if let existingID = request.sessionID, let existing = ask()?.thread(existingID),
            let spaceID = request.spaceID, let own = existing.spaceID, core.state.space(own) == nil
        {
            ask()?.place(existingID, in: spaceID)
        }
        var page = page(request.activeTabURL, title: request.activeTabTitle)
        if let quotes = request.quotes, !quotes.isEmpty {
            page = page ?? BrowserAskPageContext(link: nil, title: "")
            page?.quotes = quotes
        }
        if let side = request.sideContext {
            page = page ?? BrowserAskPageContext(link: nil, title: "")
            page?.side = BrowserAskSideContext(
                chatID: side.chatID, spaceIDs: Array(side.spaceIDs.prefix(64)),
                excerpt: String(side.excerpt.prefix(16_000)))
        }
        let attached = Self.peerTabs(request.attachedTabs, from: peer)
        if !attached.isEmpty {
            page = page ?? BrowserAskPageContext(link: nil, title: "")
            page?.peerTabs = attached
        }
        let out = request.takenOutPages.flatMap { $0.isEmpty ? nil : Set($0) }
        var takenOutTabs = Set<UUID>()
        var putBackTabs = Set(attached.map(\.id))
        if out != nil || page != nil {
            let earlier = request.sessionID.flatMap { ask()?.thread($0) }?.turns.flatMap {
                $0.attachedPage?.peerTabs ?? []
            }
            let theirs = ((earlier ?? []) + attached).map { (id: $0.id, address: $0.address) }
            for entry in Self.openPages(in: core) + theirs {
                if let out, out.contains(BrowserAskPageContext.fingerprint(of: entry.address)) {
                    takenOutTabs.insert(entry.id)
                }
                if entry.address == page?.address { putBackTabs.insert(entry.id) }
            }
        }
        let legacy =
            request.handoffContext == nil
            ? BrowserAskTurn.splitLegacyHandoff(request.prompt)
            : (handoffContext: nil, cleanPrompt: request.prompt)
        let cleanPrompt = legacy.cleanPrompt
        let prompt =
            (page?.quotes == nil && page?.side == nil)
            ? cleanPrompt : BrowserAskTurn.shown(of: cleanPrompt)
        let effectiveHandoffContext = request.handoffContext ?? legacy.handoffContext
        guard
            let thread = ask()?.hostTurn(
                sessionID: request.sessionID,
                prompt: prompt,
                steer: request.steer, workspacePath: worktree?.path ?? request.workspacePath,
                clearWorkspace: request.clearWorkspace, page: page,
                turnID: request.turnID.flatMap(UUID.init(uuidString:)),
                providerID: request.providerID, modelID: request.modelID, effortID: request.effortID,
                spaceID: request.spaceID, takenOutTabs: takenOutTabs, putBackTabs: putBackTabs,
                attachments: attachments, supportsHandwriting: request.supportsHandwriting == true,
                trustDial: request.trustDial, delegatedDepth: request.delegatedDepth,
                delegation: request.delegation, worktree: worktree, isOffloaded: request.isOffloaded == true,
                compactLimit: AskCompactionLimit(tokens: request.compactLimit),
                handoffContext: effectiveHandoffContext,
                isEphemeralOffload: request.isEphemeralOffload ?? request.isOffloaded ?? false,
                forkedFrom: request.forkedFromSessionID)
        else { return nil }
        adoptedAttachments = true
        return await encodedDetail(for: thread, requireShareableAfter: true, peer: peer)
    }

    /// Runs synchronous authorization and duplicate checks for `send`.
    private func preflightSend(_ request: RemoteChatSendRequest) -> SendPreflight {
        // A device that never heard back sends the same turn again.
        if let turnID = request.turnID.flatMap(UUID.init(uuidString:)),
            let (_, thread) = request.sessionID.flatMap({ shareableThread($0) }),
            thread.turns.contains(where: { $0.id == turnID })
        {
            return .reply(detail(thread))
        }
        let core = application.browser.core
        if let incomingDepth = request.delegatedDepth,
            incomingDepth < 0 || incomingDepth > AgentDelegationLimits.maxDepth
        {
            Self.logger.warning(
                "Rejected remote send with out-of-range delegatedDepth \(incomingDepth, privacy: .public)")
            let reply = refusal(
                of: request,
                message: String(
                    localized:
                        "Maximum delegation depth (\(AgentDelegationLimits.maxDepth)) reached. Do the work yourself instead of delegating further."
                ))
            return .reply(reply)
        }
        if let spaceID = request.spaceID,
            !Self.isShareableSpace(spaceID, in: core, spaceAccess: application.spaceAccess)
        {
            return .reply(refusal(of: request))
        }
        // The new chat takes its name and limits from the one it was forked from, and without that one has none.
        if let sourceID = request.forkedFromSessionID, request.sessionID.flatMap({ ask()?.threadMetadata($0) }) == nil {
            guard let source = ask()?.threadMetadata(sourceID) else {
                let message = String(localized: "The chat this one was forked from is no longer on your Mac.")
                return .reply(refusal(of: request, message: message))
            }
            guard isShareableThread(source) else { return .reply(refusal(of: request)) }
        }
        if let side = request.sideContext {
            for sideSpaceID in side.spaceIDs {
                if !Self.isShareableSpace(sideSpaceID, in: core, spaceAccess: application.spaceAccess) {
                    return .reply(refusal(of: request))
                }
            }
        }
        if let existingID = request.sessionID, let existing = ask()?.thread(existingID) {
            guard isShareableThread(existing) else { return .reply(nil) }
            if hasPendingSecret(existing, in: ask()) {
                Self.logger.warning(
                    "Rejected remote send for chat \(existingID.uuidString, privacy: .public) while waiting for a private secret"
                )
                let reply = refusal(
                    of: request, hasPendingSecretPrompt: true,
                    message: String(
                        localized:
                            "This chat is waiting for a private secret on your Mac. Respond or cancel it on your Mac first."
                    ))
                return .reply(reply)
            }
        }
        return .proceed
    }

    /// Validates incoming remote image attachments and writes them where the Mac keeps Ask attachments.
    nonisolated static func writeAttachments(_ incoming: [RemoteChatAttachment]) -> [BrowserAskAttachment]? {
        guard !incoming.isEmpty else { return [] }
        guard RemoteChatAttachment.areValid(incoming) else { return nil }
        let fm = FileManager.default
        var written: [BrowserAskAttachment] = []
        written.reserveCapacity(incoming.count)
        var createdFolders: [URL] = []
        createdFolders.reserveCapacity(incoming.count)
        for attachment in incoming {
            let folder = fm.temporaryDirectory.appending(
                path: "Ohm Ask Attachments/\(UUID().uuidString)", directoryHint: .isDirectory)
            do {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                createdFolders.append(folder)
                let file = folder.appending(path: attachment.sanitizedFilename)
                try attachment.data.write(to: file, options: .atomic)
                written.append(BrowserAskAttachment(id: attachment.id, fileURL: file))
            } catch {
                for folder in createdFolders { try? fm.removeItem(at: folder) }
                return nil
            }
        }
        return written
    }

    nonisolated private static func removeAttachments(_ attachments: [BrowserAskAttachment]) {
        guard !attachments.isEmpty else { return }
        let fm = FileManager.default
        for attachment in attachments {
            let folder = URL(filePath: attachment.path).deletingLastPathComponent()
            try? fm.removeItem(at: folder)
        }
    }

    private func refusal(
        of request: RemoteChatSendRequest, hasPendingSecretPrompt: Bool = false, message: String? = nil
    ) -> RemoteChatSessionDetail {
        var chat = BrowserAskThread(
            id: request.sessionID ?? UUID(), title: ChatTitle.local(for: BrowserAskTurn.shown(of: request.prompt)))
        chat.hasPendingSecretPrompt = hasPendingSecretPrompt
        var turn = BrowserAskTurn(
            id: request.turnID.flatMap(UUID.init(uuidString:)) ?? UUID(), prompt: request.prompt,
            host: .init(deviceID: nil))
        turn.state = .failed(
            message
                ?? String(
                    localized:
                        "Your Mac can’t use this Space. Unlock it there, or sync Spaces with your Mac, then try again.")
        )
        chat.turns = [turn]
        let shown = detail(chat, includeLiveSecretPrompts: false)
        var session = shown.session
        session.wasRefused = true
        return RemoteChatSessionDetail(session: session, messages: shown.messages)
    }

    static func openPages(in core: OhmKernel) -> [(id: UUID, address: String)] {
        var pages: [(id: UUID, address: String)] = []
        for ws in core.state.workspaces.values where !ws.kind.isPrivate {
            for space in ws.spaces.models {
                for tab in space.tabs.models {
                    if let address = webLink(for: tab, in: core)?.absoluteString { pages.append((tab.id, address)) }
                }
            }
        }
        return pages
    }

    private func stop(_ id: UUID, turnID: String?) -> Bool {
        guard let (ask, thread) = shareableThread(id) else { return false }
        guard !hasPendingSecret(thread, in: ask) else {
            Self.logger.warning(
                "Rejected remote stop for chat \(id.uuidString, privacy: .public) while waiting for a private secret")
            return false
        }
        if let turnID {
            guard let parsed = UUID(uuidString: turnID) else { return true }
            ask.stop(id, turn: parsed)
        } else {
            ask.stop(id)
            // With no turn to stop, what the chat waits for is what the person means.
            if !thread.isRunning { ask.cancelAllPendingWork(in: id) }
        }
        return true
    }

    private func run(_ request: RemoteAskRequest) -> RemoteAskResponse? {
        guard
            let thread = ask()?.hostTurn(
                sessionID: nil, prompt: request.prompt, steer: false, workspacePath: request.workspacePath,
                clearWorkspace: false, page: page(request.activeTabURL, title: request.activeTabTitle))
        else { return nil }
        return RemoteAskResponse(accepted: true, threadLabel: thread.title, summary: "")
    }

    private func page(_ address: String?, title: String?) -> BrowserAskPageContext? {
        guard let address, let url = URL(string: address), url.webScheme != nil else { return nil }
        let title = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return BrowserAskPageContext(
            link: application.browser.core.linkToCopy(url, title: title.isEmpty ? nil : title),
            title: title.isEmpty ? url.host() ?? address : title)
    }

    private func answer(_ decision: RemoteApprovalDecisionRequest) -> Bool {
        guard let ask = ask() else { return false }
        var matched: (thread: BrowserAskThread, approval: BrowserAskApproval)?
        for thread in ask.threads {
            if let approval = thread.turns.last?.pendingApprovals.first(where: { $0.id == decision.approvalID }) {
                matched = (thread, approval)
                break
            }
        }
        guard let (thread, approval) = matched, isShareableThread(thread) else {
            return false
        }
        if decision.approved, decision.always, approval.alwaysTitle != nil {
            ask.allowAlways(approval.id)
            return true
        }
        let effectiveWorkspacePath: String?
        if decision.approved, let chosen = decision.chosenWorkspacePath {
            switch approval.kind {
            case .action:
                Self.logger.warning("Rejected remote action approval carrying a workspace path")
                return false
            case _ where thread.hostDeviceID != nil:
                // The Mac the folder is on looks at it.
                effectiveWorkspacePath = chosen
            case .workspaceWrite, .workspaceMissing:
                guard let validated = OhmWorkspaceService.validatedWorkspaceDirectory(chosen) else {
                    Self.logger.warning("Rejected remote approval with disallowed workspace path")
                    return false
                }
                effectiveWorkspacePath = validated
            }
        } else {
            effectiveWorkspacePath = nil
        }
        ask.answer(
            decision.approvalID, allowed: decision.approved, chosenWorkspacePath: effectiveWorkspacePath,
            isFromLinkedDevice: true)
        return true
    }

    private func answer(_ answer: RemoteQuestionAnswerRequest) -> Bool {
        guard let ask = ask(),
            let thread = ask.threads.first(where: { $0.pendingQuestion?.id == answer.requestID }),
            isShareableThread(thread)
        else { return false }
        ask.respondToQuestion(
            answer.requestID, for: thread.id, answers: answer.response.answers, submitted: answer.response.submitted)
        return true
    }

    private func summary(_ thread: BrowserAskThread, includeLiveSecretPrompts: Bool = true) -> RemoteChatSessionSummary
    {
        var summary = RemoteChatSessionSummary(
            id: thread.id, title: thread.title, spaceName: "",
            preview: thread.isRunning ? "" : String((thread.turns.last?.reply ?? "").prefix(160)),
            modelLabel: thread.turns.last?.modelTitle, workspaceName: thread.workspaceName,
            workspacePath: thread.workspacePath, updatedAt: thread.updatedAt, isRunning: thread.isRunning,
            messageCount: thread.turnCount * 2,
            spaceID: thread.spaceID ?? thread.boundTabID.flatMap { application.browser.core.state.spaceID(forTab: $0) })
        summary.providerID = thread.providerID
        summary.modelID = thread.modelID
        summary.effortID = thread.effortID
        summary.tabID = thread.boundTabID
        summary.isPinned = thread.isPinned
        summary.settledAt = thread.settledAt
        summary.isUnread = thread.hasUnread
        summary.takesUnlocking = Self.takesUnlocking(thread, in: application.browser.core)
        let livePending =
            includeLiveSecretPrompts && isShareableThread(thread) && ask()?.pendingSecretPrompts[thread.id] != nil
        summary.hasPendingSecretPrompt = (thread.hasPendingSecretPrompt || livePending) ? true : nil
        summary.pendingQuestion = thread.pendingQuestion
        summary.parentThreadID = thread.parentThreadID
        summary.delegatedFrom = thread.delegatedFrom
        summary.delegatedTaskID = thread.delegatedTaskID
        summary.delegatedRole = thread.delegatedRole
        summary.forkedFromThreadID = thread.forkedFromThreadID
        summary.isFolderAgents = thread.isFolderAgents ? true : nil
        summary.delegatedTrustCeiling = thread.delegatedTrustCeiling
        summary.delegatedDepth = thread.delegatedDepth > 0 ? thread.delegatedDepth : nil
        summary.rewoundTurnIDs = thread.rewoundTurnIDs.isEmpty ? nil : thread.rewoundTurnIDs
        if let store = ask() {
            let subagents = store.subagentSummary(for: thread.id)
            summary.isWaitingForBackgroundWork = subagents.isWaitingForBackground ? true : nil
            summary.waitingSince = subagents.waitingSince
            summary.hasChildPendingApproval = subagents.hasChildPendingApproval ? true : nil
            let tasks = store.awaitedBackgroundTasks(for: thread.id).prefix(20).map {
                RemotePendingBackgroundTask(
                    id: $0.id, source: $0.source.rawValue, title: String($0.title.prefix(120)),
                    startedAt: $0.startedAt,
                    command: $0.command.map { String($0.prefix(160)) },
                    output: $0.output.map { String($0.suffix(240)) })
            }
            summary.pendingBackgroundTasks = tasks.isEmpty ? nil : tasks
        }
        return summary
    }

    nonisolated static func record(of turn: BrowserAskTurn) -> Data? {
        var turn = turn
        turn.prompt = ""
        turn.reply = ""
        turn.memoryReceipts = []
        for file in turn.attachments.indices { turn.attachments[file].path = "" }
        for step in turn.steps.indices { turn.steps[step].page?.tabID = nil }
        return try? DeviceLinkCodec.encode(turn)
    }

    nonisolated private static func messages(for turn: BrowserAskTurn) -> (
        prompt: RemoteChatMessage, reply: RemoteChatMessage
    ) {
        var reply = RemoteChatMessage(
            id: turn.id, role: "assistant", text: turn.linkingPlaces(in: turn.reply), timestamp: turn.startedAt,
            isStreaming: turn.state.isRunning, routeLabel: turn.modelTitle,
            errorMessage: turn.state.failureMessage, wasStopped: turn.state.endedEarly,
            memoryReceipts: turn.memoryReceipts.isEmpty ? nil : turn.memoryReceipts.map(receipt),
            pendingApprovals: turn.pendingApprovals.isEmpty ? nil : turn.pendingApprovals.map(approval),
            actionReceipts: turn.actionReceipts.isEmpty ? nil : turn.actionReceipts.map(actionReceipt))
        reply.record = record(of: turn)
        let prompt = RemoteChatMessage(
            id: promptID(turn.id), role: "user", text: turn.prompt, timestamp: turn.startedAt)
        return (prompt, reply)
    }

    private func detailSummary(
        _ thread: BrowserAskThread, includeLiveSecretPrompts: Bool = true
    ) -> RemoteChatSessionSummary {
        var session = summary(thread, includeLiveSecretPrompts: includeLiveSecretPrompts)
        if let sent = streamSequenceByThread[thread.id], sent.turnID == thread.runningTurn?.id {
            session.streamSequence = sent.sequence
        }
        return session
    }

    private func detail(_ thread: BrowserAskThread, includeLiveSecretPrompts: Bool = true) -> RemoteChatSessionDetail {
        // Ask may not have been on yet when hosting began.
        installEventForwarder()
        var messages: [RemoteChatMessage] = []
        messages.reserveCapacity(thread.turns.count * 2)
        for turn in thread.turns {
            let pair = Self.messages(for: turn)
            messages.append(pair.prompt)
            messages.append(pair.reply)
        }
        var session = detailSummary(thread, includeLiveSecretPrompts: includeLiveSecretPrompts)
        session.sessionRevision = RemoteChatSessionDetail.revision(
            of: messages.map { RemoteChatMessageDigest(id: $0.id, digest: $0.contentDigest) })
        return RemoteChatSessionDetail(session: session, messages: messages).boundedForTransport()
    }

    nonisolated private static func approval(_ a: BrowserAskApproval) -> RemoteChatApproval {
        .init(
            id: a.id, summary: a.summary, site: a.site, toolName: a.toolName, kind: a.kind.rawValue,
            candidatePath: a.candidatePath, detail: a.detail, fieldDiffs: a.fieldDiffs.isEmpty ? nil : a.fieldDiffs,
            actionVerb: a.actionVerb, isUndoable: a.isUndoable ? true : nil, reason: a.reason,
            alwaysTitle: a.alwaysTitle, signInNeed: a.signInNeed, appName: a.app?.name,
            opensSettings: a.app?.opensSettings, canTakeover: a.canTakeover ? true : nil)
    }

    nonisolated private static func actionReceipt(_ r: BrowserAskActionReceipt) -> RemoteChatActionReceipt {
        .init(
            id: r.id, outcome: r.outcome.rawValue, summary: r.summary, detail: r.detail,
            folderPath: r.folderPath, timestamp: r.timestamp)
    }

    nonisolated private static func receipt(_ r: BrowserAskMemoryReceipt) -> RemoteChatMemoryReceipt {
        .init(
            id: r.id, title: r.title, filePath: r.filePath, scopeLabel: r.scopeLabel,
            matchReason: r.matchReason, score: r.score, excerpt: r.excerpt ?? "", tokenCost: r.tokenCost)
    }

    /// Prompts the host Mac's owner before upgrading a paired peer to `Run Ask & Tabs`.
    /// Never auto-approves or elevates an unpaired or revoked device.
    private func requestAskAccess(from peer: PeerContext) async -> RemoteAccessUpgradeResponse {
        func deny(_ scope: DeviceLinkScope, _ message: String) -> RemoteAccessUpgradeResponse {
            .init(approved: false, grantedScope: scope, message: message)
        }
        guard let existing = bridge.device(fingerprint: peer.publicKeyFingerprint) else {
            return deny(.tabsOnly, String(localized: "This device is no longer linked."))
        }
        if existing.grantedScope >= .approve {
            return .init(approved: true, grantedScope: existing.grantedScope)
        }
        guard pendingAccessRequests.insert(existing.publicKeyFingerprint).inserted else {
            return deny(
                existing.grantedScope, String(localized: "The host Mac is still asking. Answer there, then try again."))
        }
        defer { pendingAccessRequests.remove(existing.publicKeyFingerprint) }

        let allowed = await ownerAllows(
            String(localized: "Allow “\(existing.name)” to run Agents and approve actions on this Mac"),
            for: existing.name
        )
        guard allowed, let current = bridge.device(fingerprint: existing.publicKeyFingerprint) else {
            return deny(
                existing.grantedScope,
                String(
                    localized:
                        "Not allowed on the host Mac. To allow it, set this device to Run Agents & Tabs there in Settings → Devices."
                ))
        }
        guard bridge.setAccess(.askAndTabs, for: current.id) else {
            return deny(
                current.grantedScope,
                bridge.lastError?.localizedDescription ?? String(localized: "Could not save access change."))
        }
        await server?.updatePeerScope(id: current.id, scope: .approve)
        return .init(approved: true, grantedScope: .approve)
    }

    private func ownerAllows(_ summary: String, for name: String) async -> Bool {
        final class RequestToken: Sendable {}
        NSApp.requestUserAttention(.informationalRequest)
        let action = BrowserAgentAction(
            agentName: name, summary: summary, site: String(localized: "Linked Devices"), isUndoable: true)
        let token = RequestToken()
        return await withTaskCancellationHandler {
            await accessApprovals.allows(action, for: ObjectIdentifier(token))
        } onCancel: {
            Task { @MainActor [accessApprovals] in accessApprovals.withdraw(ObjectIdentifier(token)) }
        }
    }

    private func currentHostLoad(activeTurns: Int? = nil) -> DeviceHostLoad {
        let running =
            activeTurns
            ?? (ask()?.threads.count(where: {
                $0.hostDeviceID == nil && $0.hasTurns && isShareableThread($0) && $0.isRunning
            }) ?? 0)
        return AskConcurrencyBudget.hostLoad(
            activeTurns: running, pressure: application.memoryPressure?.currentMemoryPressure() ?? .normal)
    }

    private func permissions() -> AskPermissions? { ask()?.permissions }

    private func applyPermissions(in patch: RemoteProviderSettingsPatch) -> Bool {
        guard patch != patch.withoutPermissions else { return true }
        guard let ask = ask() else { return false }
        ask.takePermissions(patch.permissions(from: ask.permissions))
        return true
    }

    nonisolated private static func promptID(_ id: UUID) -> UUID {
        var bytes = id.uuid
        bytes.15 ^= 0xFF
        return UUID(uuid: bytes)
    }
}
