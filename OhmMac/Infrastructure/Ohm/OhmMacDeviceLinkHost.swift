import AppKit
import OSLog
import OhmAgentRuntime
import OhmCore
import OhmDeviceLink
import OhmDeviceLinkHost

/// Lets this Mac host Device Link: a paired iPhone, iPad or Mac lists and
/// sends tabs, and with Ask & Tabs access runs Ask threads here, in a project
/// folder this Mac checks first. It listens on the local network only while
/// the person keeps hosting on, and serves the person's own unlocked Spaces,
/// never a private window.
@MainActor
final class OhmMacDeviceLinkHost: BrowserDeviceLinkHosting {
    // MARK: - Static Variables

    nonisolated private static let logger = Logger(subsystem: "app.ohm.browser", category: "DeviceLinkHost")

    // MARK: - Variables

    private unowned let application: BrowserMacApplication
    private let bridge: OhmDeviceLinkBridge
    private let ask: @MainActor () -> AskSessionStore?
    private let accessApprovals = BrowserAgentApprovals()
    private var pendingAccessRequests: Set<String> = []
    private let linkRequestPanel = DeviceLinkRequestPanel()
    private let mover: OhmChatMover
    private let takeover: OhmTakeoverHost
    private var server: DeviceLinkHostServer?
    private var streamSequenceByThread: [UUID: (turnID: UUID, sequence: Int)] = [:]
    private var eventContinuation: AsyncStream<(threadID: UUID, event: LinkStreamEvent)>.Continuation?
    private var eventBroadcastTask: Task<Void, Never>?
    private var chatsContinuation: AsyncStream<Void>.Continuation?
    private var chatsTask: Task<Void, Never>?
    private(set) var isHosting = false
    private(set) var listeningPort: UInt16?
    private(set) var connected: Set<UUID> = []

    // MARK: - Initializers

    init(
        application: BrowserMacApplication, bridge: OhmDeviceLinkBridge,
        ask: @escaping @MainActor () -> AskSessionStore?
    ) {
        self.application = application
        self.bridge = bridge
        self.ask = ask
        mover = OhmChatMover(
            application: application,
            link: .init(
                sendPiece: { piece, mac in
                    try await bridge.call(mac, retryOnTransportError: true) { try await $0.sendPiece(piece) }
                },
                takeChat: { arrival, mac in try await bridge.call(mac) { try await $0.takeChat(arrival) } }),
            ask: ask)
        takeover = OhmTakeoverHost(application: application, bridge: bridge, ask: ask)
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
        announceChats(on: server)
        await server.startHosting()
        listeningPort = await server.waitUntilListeningPortReady(timeout: .seconds(2))
        isHosting = true
        bridge.ownRoutes = { [weak self] in
            guard let self, isHosting else { return [] }
            return await TailscaleRouteDetector.buildHostRoutes(
                serviceName: await bridge.identity().name, port: listeningPort)
        }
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
        await takeover.stopAll(reason: .hostStopped)
        stopEventBroadcaster()
        chatsContinuation?.finish()
        chatsContinuation = nil
        chatsTask?.cancel()
        chatsTask = nil
        await server?.stopHosting()
    }

    func beginPairing(access: BrowserDeviceLinkAccess = .askAndTabs) async -> BrowserDeviceInvite? {
        guard let server else { return nil }
        let identity = await bridge.identity()
        let port = await server.waitUntilListeningPortReady(timeout: .seconds(2)) ?? listeningPort
        listeningPort = port
        let routes = await TailscaleRouteDetector.buildHostRoutes(serviceName: identity.name, port: port)
        let invite = await server.startPairingCeremony(
            routes: routes,
            grantedScope: OhmDeviceLinkBridge.scope(for: access)
        )
        guard let url = invite.toUniversalURL() else { return nil }
        return BrowserDeviceInvite(url: url, expiresAt: invite.expiresAt)
    }

    func broadcastSyncChanged() async {
        await server?.broadcastSyncChanged()
    }

    func revoke(_ id: UUID) async {
        await server?.revokePeer(id: id)
    }

    func setAccess(_ access: BrowserDeviceLinkAccess, for id: UUID) async {
        await server?.updatePeerScope(id: id, scope: OhmDeviceLinkBridge.scope(for: access))
    }

    func setRemoteTakeover(_ allowed: Bool, for id: UUID) async {
        await server?.updatePeerTakeoverPermission(id: id, allowed: allowed)
    }

    private func startEventBroadcaster(for server: DeviceLinkHostServer) {
        stopEventBroadcaster()
        let (stream, continuation) = AsyncStream<(threadID: UUID, event: LinkStreamEvent)>.makeStream(
            bufferingPolicy: .bufferingNewest(256)
        )
        eventContinuation = continuation
        eventBroadcastTask = Task { [weak self] in
            for await item in stream {
                guard !Task.isCancelled else { break }
                guard let self, self.isHosting,
                    let thread = self.ask()?.thread(item.threadID),
                    self.isShareableThread(thread)
                else { continue }
                await server.broadcastEvent(item.event, requiredScope: .approve)
            }
        }
    }

    /// Tells connected devices whenever what they would list changed. Several changes at once are told once,
    /// and nothing is observed or computed while no peer is connected.
    private func announceChats(on server: DeviceLinkHostServer) {
        chatsContinuation?.finish()
        chatsTask?.cancel()
        let (changes, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        chatsContinuation = continuation
        if !connected.isEmpty { continuation.yield() }
        chatsTask = Task { [weak self] in
            var told: RemoteChatList?
            for await _ in changes {
                do {
                    try await Task.sleep(for: .milliseconds(250))
                } catch {
                    break
                }
                guard !Task.isCancelled, let self, self.isHosting else { break }
                guard !self.connected.isEmpty else {
                    told = nil
                    continue
                }
                let chats = withObservationTracking {
                    self.chats()
                } onChange: {
                    continuation.yield()
                }
                guard chats != told else { continue }
                told = chats
                await server.broadcastChatsChanged()
            }
        }
    }

    private func stopEventBroadcaster() {
        eventContinuation?.finish()
        eventContinuation = nil
        eventBroadcastTask?.cancel()
        eventBroadcastTask = nil
    }

    private func makeServer() async -> DeviceLinkHostServer {
        let identity = await bridge.identity()
        let server = DeviceLinkHostServer(
            identity: identity, transport: LANLinkTransport(identity: identity),
            lookupPeer: { [weak self] fingerprint in await self?.bridge.device(fingerprint: fingerprint) },
            onPeerPaired: { [weak self] device in
                await self?.bridge.remember(device)
                await self?.didLink()
            },
            onPeerLeft: { [weak self] id in await self?.view(nil, on: id) },
            onSessionEnded: { [weak self] fingerprint, sessionID, peerID in
                await self?.takeover.handleSessionEnded(
                    fingerprint: fingerprint, sessionID: sessionID, peerID: peerID)
            },
            onLinkRequest: { [weak self] id, request in await self?.ask(about: request, id: id) },
            onConnectionsChange: { [weak self] connected in await self?.follow(connected) })
        await server.register(
            TabsLinkCapability(
                fetchShareableTabs: { [weak self] in await self?.shareableTabs() ?? [] },
                onReceiveSharedTab: { [weak self] request, _ in await self?.open(request.urlString) ?? false }))
        let providerSettings = LocalProviderSettingsService()
        let titles = ChatTitleWriter(settings: providerSettings)
        await server.register(
            AgentRelayCapability(
                onListChatSessions: { [weak self] in
                    await self?.chats() ?? RemoteChatList([])
                },
                onFetchChatSession: { [weak self] id in await self?.detail(id) },
                onFetchStepWork: { [weak self] request in await self?.work(request) },
                onFetchFile: { [weak self] request in
                    let allowed = await self?.shownFiles(in: request.sessionID)
                    return await Task.detached {
                        LinkedFileReader.piece(
                            for: request, shown: allowed?.files, workspacePath: allowed?.workspacePath)
                    }.value
                },
                onSendChatMessage: { [weak self] request, _ in await self?.send(request) },
                onStopChatSession: { [weak self] id, turnID, _ in await self?.stop(id, turnID: turnID) ?? false },
                onRevokeLease: { [weak self] id, _ in await self?.revokeLease(id) ?? false },
                onRestoreLease: { [weak self] id, _ in await self?.restoreLease(id) ?? false },
                onChangeChat: { [weak self] id, change in await self?.change(id, change) ?? false },
                onChangeFolder: { [weak self] path, settings in await self?.changeFolder(path, settings) ?? false },
                onBrowseFolders: { await OhmWorkspaceService().browse($0) },
                onMoveChat: { [weak self] request, peer in await self?.moveChat(request, for: peer.peerID) },
                onTakePiece: { OhmChatMover.take($0) },
                onTakeChat: { [weak self] arrival in await self?.mover.take(arrival) },
                onHearRoutes: { [weak self] routes, peer in await self?.bridge.learn(routes, of: peer.peerID) },
                onProvideRoutes: { [weak self] in await self?.currentHostRoutes() ?? [] },
                onViewChat: { [weak self] id, peer in await self?.view(id, on: peer.peerID) },
                onFetchProviderSettings: { [weak self] forceRefresh in
                    let snapshot = await Task.detached(priority: .userInitiated) {
                        providerSettings.latestSnapshot(forceRefresh: forceRefresh).redactedForRemote()
                    }.value
                    return snapshot.with(await self?.permissions())
                },
                onUpdateProviderSettings: { [weak self] patch, _ in
                    let localOnlyFields = patch.localOnlyRemoteFields
                    guard localOnlyFields.isEmpty else {
                        Self.logger.warning(
                            "Rejected remote provider settings patch with host-local fields: \(localOnlyFields.joined(separator: ", "), privacy: .public)"
                        )
                        return nil
                    }
                    guard await self?.applyPermissions(in: patch) == true else { return nil }
                    let updated: RemoteProviderSettingsSnapshot
                    do {
                        updated = try await Task.detached(priority: .userInitiated) {
                            try providerSettings.applyOrThrow(patch.withoutPermissions)
                        }.value
                    } catch {
                        Self.logger.error(
                            "Failed to persist remote provider settings patch: \(error.localizedDescription, privacy: .public)"
                        )
                        return nil
                    }
                    if let providerID = patch.providerID, patch.affectsRuntime {
                        ProviderAuthController.recordCredentialChange(for: providerID)
                        HarnessDiscovery.invalidateCache()
                    }
                    await MainActor.run {
                        if let store = self?.ask() {
                            Task { await store.refreshProviders() }
                        }
                    }
                    return updated.redactedForRemote().with(await self?.permissions())
                },
                onWriteTitle: { [weak self] request in
                    guard let title = await titles.title(for: request) else { return nil }
                    if let sessionID = request.sessionID { await self?.adoptTitle(title, for: sessionID) }
                    return title
                },
                onRequestAskAccess: { [weak self] peer in
                    guard let self else {
                        return RemoteAccessUpgradeResponse(
                            approved: false, grantedScope: peer.effectiveScope, message: "Host is unavailable.")
                    }
                    return await self.requestAskAccess(from: peer)
                },
                onRunRemoteAsk: { [weak self] request, _ in
                    await self?.run(request)
                        ?? RemoteAskResponse(accepted: false, threadLabel: "", summary: "Ask is unavailable")
                }))
        await server.register(
            ApprovalsLinkCapability { [weak self] decision, _ in
                await self?.answer(decision) ?? false
            })
        await server.register(takeover.attach(server: server))
        if let engine = bridge.syncEngine { await server.register(SyncLinkCapability(engine: engine)) }
        return server
    }

    private func didLink() { bridge.onLink?() }

    private func follow(_ connected: Set<UUID>) {
        let arrived = connected.subtracting(self.connected)
        let wasEmpty = self.connected.isEmpty
        self.connected = connected
        if wasEmpty && !connected.isEmpty {
            chatsContinuation?.yield()
        }
        bridge.onChange?()
        for id in arrived { Task { await bridge.reach(id) } }
    }

    /// Shows a device's request to link, or takes the one with `id` off the screen.
    private func ask(about request: DeviceLinkRequest?, id: UUID) {
        guard let request else { return linkRequestPanel.close(id) }
        linkRequestPanel.show(request) { [weak self] connects in
            Task { await self?.server?.answerLinkRequest(id, connects: connects) }
        }
    }

    // MARK: - Actions - Tabs

    static func shareableTabs(in browser: BrowserStore, spaceAccess: BrowserSpaceAccessController)
        -> [OhmCore.ShareableTab]
    {
        let shown = browser.shownSpace.flatMap { browser.selectedTabID(in: $0.id) }
        return browser.core.state.workspaces.values
            .filter { $0.kind.keepsAppPreferences && !$0.kind.isPrivate }
            .flatMap(\.spaces.models)
            .filter { !spaceAccess.isLocked($0) }
            .flatMap { space in
                space.tabs.models.compactMap { tab -> OhmCore.ShareableTab? in
                    guard tab.nativeView == nil, tab.placement.isPersons,
                        let address = tab.url,
                        let rawURL = URL(string: address),
                        rawURL.webScheme != nil,
                        let copiedURL = browser.core.linkToCopy(rawURL, title: tab.displayTitle).url
                    else {
                        return nil
                    }
                    return OhmCore.ShareableTab.validated(
                        id: tab.id, spaceName: space.settings.name, title: tab.displayTitle,
                        urlString: copiedURL.absoluteString, isPrivateSpace: false,
                        isActive: tab.id == shown, lastActiveAt: tab.lastActivatedAt)
                }
            }
    }

    static func receiveSharedTab(
        _ address: String, in browser: BrowserStore, spaceAccess: BrowserSpaceAccessController
    ) -> Bool {
        guard let url = URL(string: address),
            let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            !browser.isPrivateBrowsing,
            !browser.workspaceKind.isPrivate,
            let targetSpace = browser.shownSpace,
            !spaceAccess.isLocked(targetSpace),
            isShareableSpace(targetSpace.id, in: browser.core, spaceAccess: spaceAccess),
            browser.openNewTab(url: url, in: targetSpace.id) != nil
        else { return false }
        return true
    }

    private func shareableTabs() -> [OhmCore.ShareableTab] {
        Self.shareableTabs(in: application.browser, spaceAccess: application.spaceAccess)
    }

    private func open(_ address: String) -> Bool {
        guard Self.receiveSharedTab(address, in: application.browser, spaceAccess: application.spaceAccess) else {
            return false
        }
        NSApp.activate()
        return true
    }

    // MARK: - Actions - Ask

    static func isShareableSpace(
        _ spaceID: UUID, in core: OhmKernel, spaceAccess: BrowserSpaceAccessController
    ) -> Bool {
        for workspace in core.state.workspaces.values {
            guard let space = workspace.spaces.models.first(where: { $0.id == spaceID }) else { continue }
            guard workspace.kind.keepsAppPreferences, !workspace.kind.isPrivate else { return false }
            return !spaceAccess.isLocked(space)
        }
        return false
    }

    /// Whether Space `id` was deleted. Before any is loaded none is, as one that isn't there yet may be locked.
    private static func isGone(_ id: UUID, in core: OhmKernel) -> Bool {
        core.state.workspaces.values.contains { $0.kind.keepsAppPreferences && !$0.spaces.models.isEmpty }
            && core.state.space(id) == nil
    }

    static func isShareableThread(
        _ thread: BrowserAskThread, in core: OhmKernel, spaceAccess: BrowserSpaceAccessController
    ) -> Bool {
        guard thread.hostDeviceID == nil else { return false }
        // A page whose Space isn't known may be a locked one's. A Space that is gone locks nothing, as on the Mac itself.
        return thread.touchedSpaceIDs { core.state.spaceID(forTab: $0) }.allSatisfy {
            $0.map {
                isGone($0, in: core) || isShareableSpace($0, in: core, spaceAccess: spaceAccess)
            } ?? false
        }
    }

    /// Whether `thread` touches a Space that takes unlocking, open or not, or one that can't be told.
    static func takesUnlocking(_ thread: BrowserAskThread, in core: OhmKernel) -> Bool {
        thread.touchedSpaceIDs { core.state.spaceID(forTab: $0) }.contains {
            $0.map { !isGone($0, in: core) && core.state.space($0)?.settings.requiresAuthentication != false } ?? true
        }
    }

    private func isShareableThread(_ thread: BrowserAskThread) -> Bool {
        Self.isShareableThread(thread, in: application.browser.core, spaceAccess: application.spaceAccess)
    }

    private func installEventForwarder() {
        guard let store = ask(), store.onTurnEvent == nil else { return }
        store.onTurnEvent = { [weak self] threadID, turnID, event in
            guard let self, self.isHosting,
                let continuation = self.eventContinuation,
                let thread = self.ask()?.thread(threadID),
                self.isShareableThread(thread),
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
        if previous == nil, let store = ask() {
            let liveThreadIDs = Set(store.threads.map(\.id))
            streamSequenceByThread = streamSequenceByThread.filter { liveThreadIDs.contains($0.key) }
        }
        let next = previous?.turnID == turnID ? (previous?.sequence ?? 0) + 1 : 1
        switch event {
        case .completed, .failed, .stopped:
            streamSequenceByThread.removeValue(forKey: threadID)
        default:
            streamSequenceByThread[threadID] = (turnID: turnID, sequence: next)
        }
        return next
    }

    /// The whole reply with its places as whole links, since the paired device
    /// has neither the page nor how long its media runs.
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
        case .previewTabs: return nil
        case .stepFinished(let id, let isError, _): return .toolCallFinished(id: id, isError: isError)
        // Past what one frame may carry, the row still says what the step did.
        case .stepWork(let id, let work): return shared(work).map { .toolCallWork(id: id, $0) }
        case .stepOutput(let id, let chunk): return .toolCallOutput(id: id, String(chunk.suffix(200_000)))
        case .approval(let approval): return .approvalRequired(Self.approval(approval))
        case .completed(let finalText):
            let wireFinalText = finalText.flatMap { $0.utf8.count > 256_000 ? nil : $0 }
            return .completed(finalText: wireFinalText)
        case .failed(let message): return .failed(message: message)
        case .stopped: return .stopped
        case .reply, .approvalResolved, .approvalExpired, .approvalsSynced, .actionReceiptsSynced,
            .workspacePathSynced, .spaceSynced, .workspaceBound, .paidUnasked, .signInUsed, .memoryUsed, .pageRead,
            .remoteSession, .lost, .delegatedTaskUpdated:
            return nil
        }
    }

    private func chats() -> RemoteChatList {
        let core = application.browser.core
        let spaceIDs = core.state.workspaces.values.flatMap(\.spaces.models).map(\.id).filter {
            Self.isShareableSpace($0, in: core, spaceAccess: application.spaceAccess)
        }
        let chats = (ask()?.threads ?? []).filter { $0.hostDeviceID == nil && !$0.turns.isEmpty }.map { thread in
            guard isShareableThread(thread) else {
                var withheld = RemoteChatSessionSummary(id: thread.id, title: "", spaceName: "", preview: "")
                withheld.updatedAt = .distantPast
                withheld.isWithheld = true
                return withheld
            }
            return summary(thread)
        }
        var list = RemoteChatList(
            chats, isComplete: true, spaceIDs: spaceIDs.sorted { $0.uuidString < $1.uuidString })
        list.folders = Set(chats.compactMap(\.workspacePath)).sorted().compactMap { path in
            ask().map { ask in
                let known = ask.entry(of: AskFolder(path: path))
                return ChatFolder(
                    path: path, repository: known.repository, icon: known.icon, rules: known.rules,
                    settings: known.settings)
            }
        }
        return list
    }

    /// Keeps `settings` for a folder this Mac's shown chats work in, and for no other.
    private func changeFolder(_ path: String, _ settings: ChatFolderSettings) -> Bool {
        guard let ask = ask(), ask.threads.contains(where: { $0.workspacePath == path && isShareableThread($0) }) else {
            return false
        }
        ask.keep(settings, for: path)
        return true
    }

    /// Moves a chat for a linked device, to that device when it names no other, and lets go of it once it is there.
    private func moveChat(_ request: ChatMoveRequest, for device: UUID) async -> ChatMoveAnswer {
        guard let ask = ask(), let thread = ask.thread(request.sessionID), isShareableThread(thread),
            ask.moves[thread.id] == nil
        else { return .refused(String(localized: "The chat can’t move now.")) }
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

    private func change(_ id: UUID, _ change: ChatChange) -> Bool {
        guard let ask = ask(), let thread = ask.thread(id), isShareableThread(thread) else { return false }
        ask.apply(change, to: id)
        return true
    }

    /// Notes the chat a linked device shows, which is read there as it would be here.
    private func view(_ id: UUID?, on deviceID: UUID) {
        guard let ask = ask() else { return }
        ask.setViewedThread(id.flatMap(ask.thread).flatMap { isShareableThread($0) ? $0.id : nil }, onDevice: deviceID)
    }

    /// What a step of a chat the device may read ran, changed or found.
    private func work(_ request: RemoteStepWorkRequest) async -> AgentStepWork? {
        guard let store = ask(), let thread = store.thread(request.sessionID), isShareableThread(thread),
            let step = thread.turns.lazy.flatMap(\.steps).first(where: { $0.workID == request.workID })
        else { return nil }
        return await store.work(of: step, in: thread.id).flatMap(Self.shared)
    }

    /// The files the replies of chat `id` show or link, and the chat's folder, or nil when a device may not read it.
    private func shownFiles(in id: UUID) -> (files: [String], workspacePath: String?)? {
        ask()?.thread(id).flatMap { thread in
            Self.shownFiles(in: thread, core: application.browser.core, spaceAccess: application.spaceAccess)
                .map { ($0, thread.workspacePath) }
        }
    }

    static func shownFiles(
        in thread: BrowserAskThread, core: OhmKernel, spaceAccess: BrowserSpaceAccessController
    ) -> [String]? {
        isShareableThread(thread, in: core, spaceAccess: spaceAccess) ? thread.shareableFiles : nil
    }

    /// `work` for the other device: without the tab, whose ID means nothing there, and only what one frame may carry.
    private static func shared(_ work: AgentStepWork) -> AgentStepWork? {
        var shared = work
        shared.page?.tabID = nil
        guard let size = try? DeviceLinkCodec.encode(shared).count, size <= 1_500_000 else { return nil }
        return shared
    }

    private func detail(_ id: UUID) -> RemoteChatSessionDetail? {
        guard let thread = ask()?.thread(id), isShareableThread(thread) else { return nil }
        return detail(thread)
    }

    func send(_ request: RemoteChatSendRequest) -> RemoteChatSessionDetail? {
        let core = application.browser.core
        if let spaceID = request.spaceID {
            guard Self.isShareableSpace(spaceID, in: core, spaceAccess: application.spaceAccess) else {
                return refusal(of: request)
            }
            // A chat whose Space is gone goes on in the one the device now has it in.
            if let id = request.sessionID, let chat = ask()?.thread(id), let own = chat.spaceID,
                core.state.space(own) == nil
            {
                ask()?.place(id, in: spaceID)
            }
        }
        if let existingID = request.sessionID, let existing = ask()?.thread(existingID), !isShareableThread(existing) {
            return nil
        }
        let requestedTurnID = request.turnID.flatMap(UUID.init(uuidString:))
        var page = page(request.activeTabURL, title: request.activeTabTitle)
        if let quotes = request.quotes, !quotes.isEmpty {
            page = page ?? BrowserAskPageContext(link: nil, title: "")
            page?.quotes = quotes
        }
        let out = Set(request.takenOutPages ?? [])
        // Every Space's, a locked one's too: it may open while the agent works.
        let open = out.isEmpty && page == nil ? [] : Self.openPages(in: application.browser.core)
        let remoteAttachments = request.attachments ?? []
        guard let attachments = Self.writeAttachments(remoteAttachments) else {
            Self.logger.warning("Rejected remote prompt with invalid attachment payload")
            return nil
        }
        guard
            let thread = ask()?.hostTurn(
                // The quotes say themselves what the device wrote out below the prompt.
                sessionID: request.sessionID,
                prompt: page?.quotes == nil ? request.prompt : BrowserAskTurn.shown(of: request.prompt),
                steer: request.steer,
                workspacePath: request.workspacePath, clearWorkspace: request.clearWorkspace,
                page: page, turnID: requestedTurnID,
                providerID: request.providerID, modelID: request.modelID, effortID: request.effortID,
                spaceID: request.spaceID,
                takenOutTabs: Set(
                    open.filter { out.contains(BrowserAskPageContext.fingerprint(of: $0.address)) }.map(\.id)),
                putBackTabs: Set(open.filter { $0.address == page?.address }.map(\.id)),
                attachments: attachments,
                supportsHandwriting: request.supportsHandwriting == true)
        else { return nil }
        return detail(thread)
    }

    /// Validates incoming remote image attachments and writes them where the Mac keeps Ask attachments.
    /// Returns nil without writing any file if validation fails.
    static func writeAttachments(_ incoming: [RemoteChatAttachment]) -> [BrowserAskAttachment]? {
        guard !incoming.isEmpty else { return [] }
        guard RemoteChatAttachment.areValid(incoming) else { return nil }
        var written: [BrowserAskAttachment] = []
        written.reserveCapacity(incoming.count)
        var createdFolders: [URL] = []
        for attachment in incoming {
            let folder = FileManager.default.temporaryDirectory
                .appending(path: "Ohm Ask Attachments/\(UUID().uuidString)", directoryHint: .isDirectory)
            let file = folder.appending(path: attachment.sanitizedFilename)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                createdFolders.append(folder)
                try attachment.data.write(to: file, options: .atomic)
                written.append(BrowserAskAttachment(id: attachment.id, fileURL: file))
            } catch {
                for folder in createdFolders { try? FileManager.default.removeItem(at: folder) }
                return nil
            }
        }
        return written
    }

    /// An answer that says why nothing ran, for a prompt in a Space this Mac has locked or doesn't have. It never says
    /// which, and nothing of it is kept.
    private func refusal(of request: RemoteChatSendRequest) -> RemoteChatSessionDetail {
        var chat = BrowserAskThread(id: request.sessionID ?? UUID(), title: ChatTitle.local(for: request.prompt))
        var turn = BrowserAskTurn(
            id: request.turnID.flatMap(UUID.init(uuidString:)) ?? UUID(), prompt: request.prompt,
            host: .init(deviceID: nil))
        turn.state = .failed(
            String(
                localized:
                    "Your Mac can’t use this Space. Unlock it there, or sync Spaces with your Mac, then try again."))
        chat.turns = [turn]
        return detail(chat)
    }

    /// This Mac's open web pages, by the address a paired device would give them.
    static func openPages(in core: OhmKernel) -> [(id: UUID, address: String)] {
        core.state.workspaces.values.filter { !$0.kind.isPrivate }.flatMap(\.spaces.models)
            .flatMap(\.tabs.models).compactMap { tab in
                guard let url = tab.url.flatMap(URL.init(string:)), url.webScheme != nil,
                    let address = core.linkToCopy(url, title: tab.displayTitle).url?.absoluteString
                else { return nil }
                return (tab.id, address)
            }
    }

    private func adoptTitle(_ title: String, for id: UUID) {
        guard let ask = ask(), let thread = ask.thread(id), isShareableThread(thread) else { return }
        ask.adoptTitle(title, for: id)
    }

    private func stop(_ id: UUID, turnID: String?) -> Bool {
        guard let ask = ask(), let thread = ask.thread(id), isShareableThread(thread) else { return false }
        if let turnID {
            guard let parsed = UUID(uuidString: turnID) else { return true }
            ask.stop(id, turn: parsed)
        } else {
            ask.stop(id)
        }
        return true
    }

    private func revokeLease(_ id: UUID) async -> Bool {
        guard let ask = ask(), let thread = ask.thread(id), isShareableThread(thread) else { return false }
        return await ask.revokeLeaseFromRemote(id)
    }

    private func restoreLease(_ id: UUID) async -> Bool {
        guard let ask = ask(), let thread = ask.thread(id), isShareableThread(thread) else { return false }
        return await ask.restoreLeaseFromRemote(id)
    }

    private func run(_ request: RemoteAskRequest) -> RemoteAskResponse? {
        guard
            let thread = ask()?.hostTurn(
                sessionID: nil, prompt: request.prompt, steer: false, workspacePath: request.workspacePath,
                clearWorkspace: false, page: page(request.activeTabURL, title: request.activeTabTitle))
        else { return nil }
        return RemoteAskResponse(accepted: true, threadLabel: thread.title, summary: "")
    }

    /// The web page the paired device included with its prompt, or nil when
    /// it sent none.
    private func page(_ address: String?, title: String?) -> BrowserAskPageContext? {
        guard let address, let url = URL(string: address), url.webScheme != nil else { return nil }
        let title = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return BrowserAskPageContext(
            link: application.browser.core.linkToCopy(url, title: title.isEmpty ? nil : title),
            title: title.isEmpty ? url.host() ?? address : title)
    }

    private func answer(_ decision: RemoteApprovalDecisionRequest) -> Bool {
        guard let ask = ask(),
            let thread = ask.threads.first(where: { thread in
                thread.turns.last?.pendingApprovals.contains { $0.id == decision.approvalID } == true
            }),
            let approval = thread.turns.last?.pendingApprovals.first(where: { $0.id == decision.approvalID }),
            thread.hostDeviceID == nil,
            isShareableThread(thread)
        else { return false }
        if decision.approved, decision.always, approval.alwaysTitle != nil {
            ask.allowAlways(approval.id)
            return true
        }
        let effectiveWorkspacePath: String?
        if !decision.approved {
            effectiveWorkspacePath = nil
        } else if let chosen = decision.chosenWorkspacePath {
            switch approval.kind {
            case .action:
                Self.logger.warning("Rejected remote action approval carrying a workspace path")
                return false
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
        ask.answer(decision.approvalID, allowed: decision.approved, chosenWorkspacePath: effectiveWorkspacePath)
        return true
    }

    private func summary(_ thread: BrowserAskThread) -> RemoteChatSessionSummary {
        var summary = RemoteChatSessionSummary(
            id: thread.id, title: thread.title, spaceName: "",
            // A reply still being written changes all the time, and streams to whoever reads it.
            preview: thread.isRunning ? "" : String((thread.turns.last?.reply ?? "").prefix(160)),
            modelLabel: thread.turns.last?.modelTitle, workspaceName: thread.workspaceName,
            workspacePath: thread.workspacePath, updatedAt: thread.updatedAt, isRunning: thread.isRunning,
            messageCount: thread.turns.count * 2,
            spaceID: thread.spaceID ?? thread.boundTabID.flatMap { application.browser.core.state.spaceID(forTab: $0) })
        summary.providerID = thread.providerID
        summary.modelID = thread.modelID
        summary.effortID = thread.effortID
        summary.tabID = thread.boundTabID
        summary.isPinned = thread.isPinned
        summary.settledAt = thread.settledAt
        summary.isUnread = thread.hasUnread
        summary.takesUnlocking = Self.takesUnlocking(thread, in: application.browser.core)
        return summary
    }

    /// `turn` as this Mac's archive keeps it, without what its messages already say, the notes it used, or where the
    /// person's files are.
    static func record(of turn: BrowserAskTurn) -> Data? {
        var turn = turn
        turn.prompt = ""
        turn.reply = ""
        turn.memoryReceipts = []
        for file in turn.attachments.indices { turn.attachments[file].path = "" }
        for step in turn.steps.indices { turn.steps[step].page?.tabID = nil }
        return try? DeviceLinkCodec.encode(turn)
    }

    /// The thread as the paired device reads it: each turn's prompt, then its
    /// reply, whose ID is the turn's, which says why the turn failed or that
    /// it stopped, so the device offers Retry rather than an empty answer,
    /// and which names the memory notes the turn's agent received.
    private func detail(_ thread: BrowserAskThread) -> RemoteChatSessionDetail {
        let messages = thread.turns.flatMap { turn in
            var reply = RemoteChatMessage(
                id: turn.id, role: "assistant", text: turn.linkingPlaces(in: turn.reply), timestamp: turn.startedAt,
                isStreaming: turn.state.isRunning, routeLabel: turn.modelTitle,
                errorMessage: turn.state.failureMessage, wasStopped: turn.state.endedEarly,
                memoryReceipts: turn.memoryReceipts.isEmpty ? nil : turn.memoryReceipts.map(Self.receipt),
                pendingApprovals: turn.pendingApprovals.isEmpty ? nil : turn.pendingApprovals.map(Self.approval),
                actionReceipts: turn.actionReceipts.isEmpty ? nil : turn.actionReceipts.map(Self.actionReceipt))
            reply.record = Self.record(of: turn)
            return [
                RemoteChatMessage(
                    id: Self.promptID(turn.id), role: "user", text: turn.prompt, timestamp: turn.startedAt),
                reply,
            ]
        }
        return RemoteChatSessionDetail(session: summary(thread), messages: messages).boundedForTransport()
    }

    private static func approval(_ approval: BrowserAskApproval) -> RemoteChatApproval {
        RemoteChatApproval(
            id: approval.id, summary: approval.summary, site: approval.site, toolName: approval.toolName,
            kind: approval.kind.rawValue, candidatePath: approval.candidatePath, detail: approval.detail,
            fieldDiffs: approval.fieldDiffs.isEmpty ? nil : approval.fieldDiffs,
            actionVerb: approval.actionVerb,
            isUndoable: approval.isUndoable ? true : nil, reason: approval.reason, alwaysTitle: approval.alwaysTitle,
            signInNeed: approval.signInNeed,
            canTakeover: approval.canTakeover ? true : nil)
    }

    private static func actionReceipt(_ receipt: BrowserAskActionReceipt) -> RemoteChatActionReceipt {
        RemoteChatActionReceipt(
            id: receipt.id, outcome: receipt.outcome.rawValue, summary: receipt.summary, detail: receipt.detail,
            folderPath: receipt.folderPath, timestamp: receipt.timestamp)
    }

    private static func receipt(_ receipt: BrowserAskMemoryReceipt) -> RemoteChatMemoryReceipt {
        RemoteChatMemoryReceipt(
            id: receipt.id, title: receipt.title, filePath: receipt.filePath, scopeLabel: receipt.scopeLabel,
            matchReason: receipt.matchReason, score: receipt.score, excerpt: receipt.excerpt ?? "",
            tokenCost: receipt.tokenCost)
    }

    /// Prompts the host Mac's owner before upgrading a paired `Tabs & Read Ask` peer to
    /// `Run Ask & Tabs`. Never auto-approves, even in Full Access, and never elevates an
    /// unpaired or revoked device.
    private func requestAskAccess(from peer: PeerContext) async -> RemoteAccessUpgradeResponse {
        guard let existing = bridge.device(fingerprint: peer.publicKeyFingerprint) else {
            return RemoteAccessUpgradeResponse(
                approved: false, grantedScope: .tabsOnly, message: String(localized: "This device is no longer linked.")
            )
        }
        if existing.grantedScope >= .approve {
            return RemoteAccessUpgradeResponse(approved: true, grantedScope: existing.grantedScope)
        }
        guard !pendingAccessRequests.contains(existing.publicKeyFingerprint) else {
            return RemoteAccessUpgradeResponse(
                approved: false,
                grantedScope: existing.grantedScope,
                message: String(localized: "The host Mac is still asking. Answer there, then try again.")
            )
        }
        pendingAccessRequests.insert(existing.publicKeyFingerprint)
        defer { pendingAccessRequests.remove(existing.publicKeyFingerprint) }

        let allowed = await ownerAllows(
            String(localized: "Allow “\(existing.name)” to run Ask and approve actions on this Mac"), for: existing.name
        )

        guard allowed, let current = bridge.device(fingerprint: existing.publicKeyFingerprint) else {
            return RemoteAccessUpgradeResponse(
                approved: false,
                grantedScope: existing.grantedScope,
                message: String(
                    localized:
                        "Not allowed on the host Mac. To allow it, set this device to Run Ask & Tabs there in Settings → Devices."
                )
            )
        }
        guard bridge.setAccess(.askAndTabs, for: current.id) else {
            return RemoteAccessUpgradeResponse(
                approved: false,
                grantedScope: current.grantedScope,
                message: bridge.lastError?.localizedDescription ?? String(localized: "Could not save access change.")
            )
        }
        await server?.updatePeerScope(id: current.id, scope: .approve)
        return RemoteAccessUpgradeResponse(approved: true, grantedScope: .approve)
    }

    /// Asks whoever sits at this Mac about `summary`, which the device `name` wants.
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

    private func permissions() -> AskPermissions? { ask()?.permissions }

    /// Applies the permissions a device asks for. Only one its owner lets run Ask and approve actions here gets this far,
    /// and it could say yes to everything anyway.
    private func applyPermissions(in patch: RemoteProviderSettingsPatch) -> Bool {
        guard patch != patch.withoutPermissions else { return true }
        guard let ask = ask() else { return false }
        ask.takePermissions(patch.permissions(from: ask.permissions))
        return true
    }

    /// The ID of turn `id`'s prompt message, which differs from the reply's.
    private static func promptID(_ id: UUID) -> UUID {
        var bytes = id.uuid
        bytes.15 ^= 0xFF
        return UUID(uuid: bytes)
    }
}
