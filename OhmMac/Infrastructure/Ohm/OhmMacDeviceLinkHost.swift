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
        await server.startHosting()
        isHosting = true
    }

    func stop() async {
        await server?.stopHosting()
        isHosting = false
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
    }

    func setAccess(_ access: BrowserDeviceLinkAccess, for id: UUID) async {
        await server?.updatePeerScope(
            id: id, scope: OhmDeviceLinkBridge.scope(for: access), trustDial: Self.currentTrustDial())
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
                        providerSettings.snapshot(forceRefresh: forceRefresh)
                    }.value
                },
                onUpdateProviderSettings: { [weak self] patch, _ in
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
                    return updated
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
        return browser.core.state.workspaces.values.filter(\.kind.keepsAppPreferences)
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
        guard let url = URL(string: address), url.webScheme != nil, application.browser.openNewTab(url: url) != nil
        else { return false }
        NSApp.activate()
        return true
    }

    // MARK: - Actions - Ask

    private func isShareableThread(_ thread: BrowserAskThread) -> Bool {
        guard thread.hostDeviceID == nil else { return false }
        if let spaceID = thread.spaceID {
            let spaces = application.browser.core.state.workspaces.values
                .filter(\.kind.keepsAppPreferences)
                .flatMap(\.spaces.models)
            guard let space = spaces.first(where: { $0.id == spaceID }),
                !application.spaceAccess.isLocked(space)
            else { return false }
        }
        return true
    }

    private func installEventForwarderIfNeeded() {
        guard let store = ask(), store.onTurnEvent == nil else { return }
        store.onTurnEvent = { [weak self] threadID, turnID, event in
            guard let self, let server = self.server,
                let thread = self.ask()?.thread(threadID),
                self.isShareableThread(thread),
                let wire = Self.streamEvent(from: event)
            else { return }
            let sequence = self.nextSequence(for: threadID, turnID: turnID, event: wire)
            guard let frame = try? wire.toLinkEvent(sessionID: threadID, turnID: turnID.uuidString, sequence: sequence)
            else { return }
            Task { await server.broadcastEvent(frame, requiredScope: .approve) }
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
        guard let ask = ask() else { return false }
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
