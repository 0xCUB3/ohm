import AppKit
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
    // MARK: - Variables

    private unowned let application: BrowserMacApplication
    private let bridge: OhmDeviceLinkBridge
    private let ask: @MainActor () -> AskSessionStore?
    private var server: DeviceLinkHostServer?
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
        var routes = [OhmCore.LinkRoute(kind: .bonjourLAN, endpoint: identity.name, serviceName: identity.name)]
        if let tailscale = await TailscaleRouteProbe.detectTailscaleRoute() {
            routes.append(tailscale)
        }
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
        await server?.updatePeerScope(id: id, scope: OhmDeviceLinkBridge.scope(for: access), trustDial: .ask)
    }

    private func makeServer() async -> DeviceLinkHostServer {
        let identity = await bridge.identity()
        let server = DeviceLinkHostServer(
            identity: identity, transport: LANLinkTransport(localDeviceID: identity.deviceID),
            lookupPeer: { [weak self] fingerprint in await self?.bridge.device(fingerprint: fingerprint) },
            lookupTrustDial: { .ask },
            onPeerPaired: { [weak self] device in await self?.bridge.remember(device) })
        await server.register(
            TabsLinkCapability(
                fetchShareableTabs: { [weak self] in await self?.shareableTabs() ?? [] },
                onReceiveSharedTab: { [weak self] request, _ in await self?.open(request.urlString) ?? false }))
        await server.register(
            AgentRelayCapability(
                onListChatSessions: { [weak self] in await self?.sessions() ?? [] },
                onFetchChatSession: { [weak self] id in await self?.detail(id) },
                onSendChatMessage: { [weak self] request, _ in await self?.send(request) },
                onStopChatSession: { [weak self] id, _ in await self?.stop(id) ?? false },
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
                    guard tab.nativeView == nil, let address = tab.url, URL(string: address)?.webScheme != nil else {
                        return nil
                    }
                    return OhmCore.ShareableTab(
                        id: tab.id, spaceName: space.settings.name, title: tab.displayTitle, urlString: address,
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

    private func sessions() -> [RemoteChatSessionSummary] {
        ask()?.threads.filter { $0.hostDeviceID == nil }.map(summary) ?? []
    }

    private func detail(_ id: UUID) -> RemoteChatSessionDetail? {
        ask()?.thread(id).map(detail)
    }

    private func send(_ request: RemoteChatSendRequest) -> RemoteChatSessionDetail? {
        guard
            let thread = ask()?.hostTurn(
                sessionID: request.sessionID, prompt: request.prompt, steer: request.steer,
                workspacePath: request.workspacePath, clearWorkspace: request.clearWorkspace,
                page: page(request.activeTabURL, title: request.activeTabTitle))
        else { return nil }
        startRelayStream(for: thread.id)
        return detail(thread)
    }

    private func startRelayStream(for threadID: UUID) {
        guard let server else { return }
        Task { @MainActor [weak self] in
            var sentReplyCount = 0
            var sentStepCount = 0
            var sentApprovalIDs: Set<UUID> = []
            while let self, let thread = self.ask()?.thread(threadID), let turn = thread.turns.last {
                if turn.reply.count > sentReplyCount {
                    let delta = String(turn.reply.dropFirst(sentReplyCount))
                    sentReplyCount = turn.reply.count
                    await server.broadcastAgentEvent(.textDelta(delta), sessionID: threadID)
                }
                if turn.steps.count > sentStepCount {
                    for step in turn.steps.dropFirst(sentStepCount) {
                        await server.broadcastAgentEvent(
                            .toolCallStarted(id: step.id, toolName: step.toolName), sessionID: threadID)
                        if let detail = step.detail {
                            await server.broadcastAgentEvent(
                                .toolCallDetail(id: step.id, detail: detail), sessionID: threadID)
                        }
                        if step.isFinished {
                            await server.broadcastAgentEvent(
                                .toolCallFinished(id: step.id, isError: step.isError), sessionID: threadID)
                        }
                    }
                    sentStepCount = turn.steps.count
                }
                for approval in turn.pendingApprovals where sentApprovalIDs.insert(approval.id).inserted {
                    await server.broadcastAgentEvent(.approvalRequired(Self.approval(approval)), sessionID: threadID)
                }
                if !turn.state.isRunning {
                    switch turn.state {
                    case .done:
                        await server.broadcastAgentEvent(.completed(finalText: turn.reply), sessionID: threadID)
                    case .failed(let message):
                        await server.broadcastAgentEvent(.failed(message: message), sessionID: threadID)
                    case .stopped, .redirected:
                        await server.broadcastAgentEvent(.stopped, sessionID: threadID)
                    case .running:
                        break
                    }
                    return
                }
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }

    private func stop(_ id: UUID) -> Bool {
        guard let ask = ask(), ask.thread(id) != nil else { return false }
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
            id: thread.id, title: thread.title, spaceName: "", preview: thread.turns.last?.reply ?? "",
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
        return RemoteChatSessionDetail(session: summary(thread), messages: messages)
    }

    private static func approval(_ approval: BrowserAskApproval) -> RemoteChatApproval {
        RemoteChatApproval(
            id: approval.id, summary: approval.summary, site: approval.site, toolName: approval.toolName,
            kind: approval.kind.rawValue, candidatePath: approval.candidatePath, detail: approval.detail)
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
