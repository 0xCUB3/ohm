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
    private var server: DeviceLinkHostServer?
    private var streamSequenceByThread: [UUID: (turnID: UUID, sequence: Int)] = [:]
    private var eventContinuation: AsyncStream<LinkStreamEvent>.Continuation?
    private var eventBroadcastTask: Task<Void, Never>?
    private var trustDialObserver: NSObjectProtocol?
    private var trustDialTask: Task<Void, Never>?
    private var lastTrustDial: TrustDialMode = .ask
    private(set) var isHosting = false

    // MARK: - Initializers

    init(
        application: BrowserMacApplication, bridge: OhmDeviceLinkBridge,
        ask: @escaping @MainActor () -> AskSessionStore?
    ) {
        self.application = application
        self.bridge = bridge
        self.ask = ask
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
        await server.startHosting()
        isHosting = true
        installTrustDialObserver()
    }

    func stop() async {
        isHosting = false
        removeTrustDialObserver()
        stopEventBroadcaster()
        await server?.stopHosting()
    }

    func beginPairing() async -> BrowserDeviceInvite? {
        guard let server else { return nil }
        let identity = await bridge.identity()
        let routes = [OhmCore.LinkRoute(kind: .bonjourLAN, endpoint: identity.name, serviceName: identity.name)]
        let invite = await server.startPairingCeremony(routes: routes)
        guard let url = invite.toUniversalURL() else { return nil }
        return BrowserDeviceInvite(url: url, code: invite.formattedCode, expiresAt: invite.expiresAt)
    }

    func cancelPairing() async {
        await server?.cancelPairingCeremony()
    }

    func revoke(_ id: UUID) async {
        await server?.revokePeer(id: id)
        await server?.updateAllTrustDials(Self.currentTrustDial())
    }

    func updateAllTrustDials(_ dial: TrustDialMode) async {
        lastTrustDial = dial
        await server?.updateAllTrustDials(dial)
    }

    func setAccess(_ access: BrowserDeviceLinkAccess, for id: UUID) async {
        await server?.updatePeerScope(
            id: id, scope: OhmDeviceLinkBridge.scope(for: access), trustDial: Self.currentTrustDial())
    }

    private func startEventBroadcaster(for server: DeviceLinkHostServer) {
        stopEventBroadcaster()
        let (stream, continuation) = AsyncStream<LinkStreamEvent>.makeStream(bufferingPolicy: .unbounded)
        eventContinuation = continuation
        eventBroadcastTask = Task {
            for await frame in stream {
                guard !Task.isCancelled else { break }
                await server.broadcastEvent(frame, requiredScope: .approve)
            }
        }
    }

    private func stopEventBroadcaster() {
        eventContinuation?.finish()
        eventContinuation = nil
        eventBroadcastTask?.cancel()
        eventBroadcastTask = nil
    }

    private func installTrustDialObserver() {
        guard trustDialObserver == nil else { return }
        lastTrustDial = Self.currentTrustDial()
        trustDialObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: UserDefaults.standard,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isHosting else { return }
                let current = Self.currentTrustDial()
                guard current != self.lastTrustDial else { return }
                self.lastTrustDial = current
                let previous = self.trustDialTask
                self.trustDialTask = Task { [weak self] in
                    _ = await previous?.value
                    await self?.server?.updateAllTrustDials(current)
                }
            }
        }
    }

    private func removeTrustDialObserver() {
        if let observer = trustDialObserver {
            NotificationCenter.default.removeObserver(observer)
            trustDialObserver = nil
        }
        trustDialTask?.cancel()
        trustDialTask = nil
    }

    nonisolated private static func hasHostLocalFields(_ patch: RemoteProviderSettingsPatch) -> Bool {
        patch.customBinaryPath != nil || patch.customArguments != nil || patch.homePath != nil
            || patch.apiKey != nil || patch.addProviderKindID != nil || patch.removeProvider == true
            || patch.resetProvider == true || patch.authMethod != nil || patch.gcpProject != nil
            || patch.gcpLocation != nil
    }

    nonisolated private static func scrubbedForRemote(
        _ snapshot: RemoteProviderSettingsSnapshot
    ) -> RemoteProviderSettingsSnapshot {
        RemoteProviderSettingsSnapshot(
            checkedAt: snapshot.checkedAt,
            defaultProviderID: snapshot.defaultProviderID,
            providers: snapshot.providers.map { status in
                RemoteProviderStatus(
                    id: status.id,
                    baseKindID: status.baseKindID,
                    title: status.title,
                    displayNameOverride: status.displayNameOverride,
                    symbol: status.symbol,
                    isInstalled: status.isInstalled,
                    isEnabled: status.isEnabled,
                    version: status.version,
                    authStatus: status.authStatus,
                    authDetail: nil,
                    signInHint: status.signInHint,
                    detectedBinaryPath: nil,
                    customBinaryPath: nil,
                    defaultArguments: status.defaultArguments,
                    customArguments: [],
                    supportsCustomArguments: status.supportsCustomArguments,
                    isRemovable: status.isRemovable,
                    defaultModelID: status.defaultModelID,
                    defaultEffortID: status.defaultEffortID,
                    authMethod: status.authMethod,
                    homePath: nil,
                    gcpProject: nil,
                    gcpLocation: nil,
                    hasAPIKey: status.hasAPIKey,
                    models: status.models
                )
            },
            catalog: snapshot.catalog
        )
    }

    private static func currentTrustDial() -> TrustDialMode {
        switch OhmAskTrust.saved.dial {
        case .look: return .look
        case .ask: return .ask
        case .handsFree: return .handsFree
        }
    }

    private func makeServer() async -> DeviceLinkHostServer {
        let identity = await bridge.identity()
        let server = DeviceLinkHostServer(
            identity: identity, transport: LANLinkTransport(localDeviceID: identity.deviceID),
            lookupPeer: { [weak self] fingerprint in await self?.bridge.device(fingerprint: fingerprint) },
            lookupTrustDial: { await MainActor.run { Self.currentTrustDial() } },
            onPeerPaired: { [weak self] device in await self?.bridge.remember(device) })
        await server.register(
            TabsLinkCapability(
                fetchShareableTabs: { [weak self] in await self?.shareableTabs() ?? [] },
                onReceiveSharedTab: { [weak self] request, _ in await self?.open(request.urlString) ?? false }))
        let providerSettings = LocalProviderSettingsService()
        await server.register(
            AgentRelayCapability(
                onListChatSessions: { [weak self] in await self?.sessions() ?? [] },
                onFetchChatSession: { [weak self] id in await self?.detail(id) },
                onSendChatMessage: { [weak self] request, _ in await self?.send(request) },
                onStopChatSession: { [weak self] id, _ in await self?.stop(id) ?? false },
                onFetchProviderSettings: { forceRefresh in
                    await Task.detached(priority: .userInitiated) {
                        Self.scrubbedForRemote(providerSettings.snapshot(forceRefresh: forceRefresh))
                    }.value
                },
                onUpdateProviderSettings: { [weak self] patch, _ in
                    guard !Self.hasHostLocalFields(patch) else {
                        Self.logger.warning("Rejected remote provider settings patch with host-local fields")
                        return nil
                    }
                    let updated: RemoteProviderSettingsSnapshot
                    do {
                        updated = try await Task.detached(priority: .userInitiated) {
                            try providerSettings.applyOrThrow(patch)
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
                    return Self.scrubbedForRemote(updated)
                },
                onRunRemoteAsk: { [weak self] request, _ in
                    await self?.run(request)
                        ?? RemoteAskResponse(accepted: false, threadLabel: "", summary: "Ask is unavailable")
                }))
        await server.register(
            ApprovalsLinkCapability { [weak self] decision, _ in
                await self?.answer(decision) ?? false
            })
        return server
    }

    // MARK: - Actions - Tabs

    private func shareableTabs() -> [OhmCore.ShareableTab] {
        let browser = application.browser
        let shown = browser.shownSpace.flatMap { browser.selectedTabID(in: $0.id) }
        return browser.core.state.workspaces.values
            .filter { $0.kind.keepsAppPreferences && !$0.kind.isPrivate }
            .flatMap(\.spaces.models)
            .filter { !application.spaceAccess.isLocked($0) }
            .flatMap { space in
                space.tabs.models.compactMap { tab -> OhmCore.ShareableTab? in
                    guard tab.nativeView == nil,
                        let address = tab.url,
                        let rawURL = URL(string: address),
                        rawURL.webScheme != nil,
                        let copiedURL = browser.core.linkToCopy(rawURL, title: tab.displayTitle).url
                    else {
                        return nil
                    }
                    return OhmCore.ShareableTab(
                        id: tab.id, spaceName: space.settings.name, title: tab.displayTitle,
                        urlString: copiedURL.absoluteString,
                        isActive: tab.id == shown, lastActiveAt: tab.lastActivatedAt)
                }
            }
    }

    private func open(_ address: String) -> Bool {
        let browser = application.browser
        guard let url = URL(string: address),
            let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            !browser.isPrivateBrowsing,
            !browser.workspaceKind.isPrivate,
            let targetSpace = browser.shownSpace,
            !application.spaceAccess.isLocked(targetSpace),
            isShareableSpace(targetSpace.id),
            browser.openNewTab(url: url, in: targetSpace.id) != nil
        else { return false }
        NSApp.activate()
        return true
    }

    // MARK: - Actions - Ask

    private func isShareableSpace(_ spaceID: UUID) -> Bool {
        for workspace in application.browser.core.state.workspaces.values {
            guard let space = workspace.spaces.models.first(where: { $0.id == spaceID }) else { continue }
            guard workspace.kind.keepsAppPreferences, !workspace.kind.isPrivate else { return false }
            return !application.spaceAccess.isLocked(space)
        }
        return false
    }

    private func spaceID(forTabID tabID: UUID) -> UUID? {
        for workspace in application.browser.core.state.workspaces.values {
            for space in workspace.spaces.models where space.tabs.models.contains(where: { $0.id == tabID }) {
                return space.id
            }
        }
        return nil
    }

    private func isShareableThread(_ thread: BrowserAskThread) -> Bool {
        guard thread.hostDeviceID == nil else { return false }
        var spaceIDs = Set<UUID>()
        if let spaceID = thread.spaceID {
            spaceIDs.insert(spaceID)
        }
        for turn in thread.turns {
            if let spaceID = turn.spaceID {
                spaceIDs.insert(spaceID)
            }
        }
        if let boundTabID = thread.boundTabID, let boundSpaceID = spaceID(forTabID: boundTabID) {
            spaceIDs.insert(boundSpaceID)
        }
        return spaceIDs.allSatisfy(isShareableSpace)
    }

    private func installEventForwarderIfNeeded() {
        guard let store = ask(), store.onTurnEvent == nil else { return }
        store.onTurnEvent = { [weak self] threadID, turnID, event in
            guard let self, self.isHosting,
                let continuation = self.eventContinuation,
                let thread = self.ask()?.thread(threadID),
                self.isShareableThread(thread),
                let wire = Self.streamEvent(from: event)
            else { return }
            let sequence = self.nextSequence(for: threadID, turnID: turnID, event: wire)
            guard let frame = try? wire.toLinkEvent(sessionID: threadID, turnID: turnID.uuidString, sequence: sequence)
            else { return }
            continuation.yield(frame)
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

    private static func streamEvent(from event: BrowserAskEvent) -> RemoteAgentStreamEvent? {
        switch event {
        case .textDelta(let chunk): return .textDelta(chunk)
        case .reasoningDelta(let chunk): return .reasoningDelta(chunk)
        case .modelResolved(let label): return .modelResolved(label)
        case .stepStarted(let id, let toolName): return .toolCallStarted(id: id, toolName: toolName)
        case .stepDetail(let id, let detail): return .toolCallDetail(id: id, detail: detail)
        case .stepFinished(let id, let isError): return .toolCallFinished(id: id, isError: isError)
        case .approval(let approval): return .approvalRequired(Self.approval(approval))
        case .completed(let finalText):
            let wireFinalText = finalText.flatMap { $0.utf8.count > 256_000 ? nil : $0 }
            return .completed(finalText: wireFinalText)
        case .failed(let message): return .failed(message: message)
        case .stopped: return .stopped
        case .reply, .approvalResolved, .approvalsSynced, .actionReceiptsSynced,
            .workspacePathSynced, .workspaceBound, .memoryUsed, .remoteSession:
            return nil
        }
    }

    private func sessions() -> [RemoteChatSessionSummary] {
        ask()?.threads.filter { isShareableThread($0) }.map(summary) ?? []
    }

    private func detail(_ id: UUID) -> RemoteChatSessionDetail? {
        guard let thread = ask()?.thread(id), isShareableThread(thread) else { return nil }
        return detail(thread)
    }

    private func send(_ request: RemoteChatSendRequest) -> RemoteChatSessionDetail? {
        installEventForwarderIfNeeded()
        if let existingID = request.sessionID, let existing = ask()?.thread(existingID), !isShareableThread(existing) {
            return nil
        }
        let requestedTurnID = request.turnID.flatMap(UUID.init(uuidString:))
        guard
            let thread = ask()?.hostTurn(
                sessionID: request.sessionID, prompt: request.prompt, steer: request.steer,
                workspacePath: request.workspacePath, clearWorkspace: request.clearWorkspace,
                page: page(request.activeTabURL, title: request.activeTabTitle),
                turnID: requestedTurnID)
        else { return nil }
        return detail(thread)
    }

    private func stop(_ id: UUID) -> Bool {
        guard let ask = ask(), let thread = ask.thread(id), isShareableThread(thread) else { return false }
        ask.stop(id)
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
            thread.hostDeviceID == nil,
            isShareableThread(thread)
        else { return false }
        ask.answer(decision.approvalID, allowed: decision.approved, chosenWorkspacePath: decision.chosenWorkspacePath)
        return true
    }

    private func summary(_ thread: BrowserAskThread) -> RemoteChatSessionSummary {
        RemoteChatSessionSummary(
            id: thread.id, title: thread.title, spaceName: "",
            preview: String((thread.turns.last?.reply ?? "").prefix(160)),
            modelLabel: thread.turns.last?.modelTitle, workspaceName: thread.workspaceName,
            workspacePath: thread.workspacePath, updatedAt: thread.updatedAt, isRunning: thread.isRunning,
            messageCount: thread.turns.count * 2)
    }

    /// The thread as the paired device reads it: each turn's prompt, then its
    /// reply, whose ID is the turn's, which says why the turn failed or that
    /// it stopped, so the device offers Retry rather than an empty answer,
    /// and which names the memory notes the turn's agent received.
    private func detail(_ thread: BrowserAskThread) -> RemoteChatSessionDetail {
        let messages = thread.turns.flatMap { turn in
            [
                RemoteChatMessage(
                    id: Self.promptID(turn.id), role: "user", text: turn.prompt, timestamp: turn.startedAt),
                RemoteChatMessage(
                    id: turn.id, role: "assistant", text: turn.reply, timestamp: turn.startedAt,
                    isStreaming: turn.state.isRunning, routeLabel: turn.modelTitle,
                    errorMessage: turn.state.failureMessage, wasStopped: turn.state.endedEarly,
                    memoryReceipts: turn.memoryReceipts.isEmpty ? nil : turn.memoryReceipts.map(Self.receipt),
                    pendingApprovals: turn.pendingApprovals.isEmpty ? nil : turn.pendingApprovals.map(Self.approval),
                    actionReceipts: turn.actionReceipts.isEmpty ? nil : turn.actionReceipts.map(Self.actionReceipt)),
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
            isUndoable: approval.isUndoable ? true : nil)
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

    /// The ID of turn `id`'s prompt message, which differs from the reply's.
    private static func promptID(_ id: UUID) -> UUID {
        var bytes = id.uuid
        bytes.15 ^= 0xFF
        return UUID(uuid: bytes)
    }
}
