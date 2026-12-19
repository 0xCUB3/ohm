import Foundation
import OhmDeviceLink

/// Runs Ask turns on a paired Mac over Device Link: sends the prompt to the
/// Mac's chat session for the thread, then reads the session until the
/// Mac's reply settles. The turn's ID on the Mac is the session and the
/// reply's message, which Stop and Redirect keep apart from the next turn.
@MainActor
final class OhmRemoteAskBackend: BrowserAskBackend {
    // MARK: - Static Variables

    private static let pollInterval: Duration = .milliseconds(700)
    /// How long a turn may go without the Mac answering before it fails.
    private static let silenceLimit: Duration = .seconds(30)

    // MARK: - Variables

    private let bridge: OhmDeviceLinkBridge

    // MARK: - Initializers

    init(bridge: OhmDeviceLinkBridge) {
        self.bridge = bridge
    }

    // MARK: - Actions - Turns

    func providers() async -> [BrowserAskProvider] { [] }

    func run(_ request: BrowserAskTurnRequest) -> AsyncStream<BrowserAskEvent> {
        AsyncStream { continuation in
            let task = Task { @MainActor in
                await self.run(request, continuation)
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(_ request: BrowserAskTurnRequest, _ continuation: AsyncStream<BrowserAskEvent>.Continuation) async
    {
        guard let host = request.hostDeviceID else {
            continuation.yield(.failed(String(localized: "Pair a Mac to use Ask on this device.")))
            return
        }
        let send = RemoteChatSendRequest(
            sessionID: request.remoteSessionID, prompt: request.prompt, steer: request.steer,
            activeTabURL: request.page?.address, activeTabTitle: request.page?.title,
            workspacePath: request.workspacePath, clearWorkspace: request.clearWorkspace)
        var detail: RemoteChatSessionDetail
        do {
            detail = try await bridge.call(host) { try await $0.sendChatMessage(send) }
        } catch {
            continuation.yield(.failed(error.localizedDescription))
            return
        }
        let sessionID = detail.session.id
        continuation.yield(.remoteSession(sessionID))
        var reply = ""
        var receipts: [RemoteChatMemoryReceipt] = []
        var pendingApprovals: [RemoteChatApproval] = []
        var actionReceipts: [RemoteChatActionReceipt] = []
        var knownWorkspacePath: String? = request.workspacePath
        var lastAnswer = ContinuousClock.now

        // Subscribe to live server-pushed SecureChannel stream frames so token deltas,
        // tool-call timelines, and approvals arrive immediately with zero polling lag.
        var sawLiveFrame = false
        var liveStreamFinished = false
        let liveTask: Task<Void, Never>?
        if let eventStream = await bridge.subscribeAgentEvents(host, sessionID: sessionID) {
            liveTask = Task { @MainActor in
                for await event in eventStream {
                    guard !Task.isCancelled else { break }
                    sawLiveFrame = true
                    lastAnswer = .now
                    switch event {
                    case .textDelta(let chunk):
                        reply += chunk
                        continuation.yield(.textDelta(chunk))
                    case .reasoningDelta(let chunk):
                        continuation.yield(.reasoningDelta(chunk))
                    case .modelResolved(let label):
                        continuation.yield(.modelResolved(label))
                    case .toolCallStarted(let id, let toolName):
                        continuation.yield(.stepStarted(id: id, toolName: toolName))
                    case .toolCallDetail(let id, let detail):
                        continuation.yield(.stepDetail(id: id, detail: detail))
                    case .toolCallFinished(let id, let isError):
                        continuation.yield(.stepFinished(id: id, isError: isError))
                    case .approvalRequired(let approval):
                        continuation.yield(.approval(Self.approval(approval)))
                    case .secretPrompt(let id, let label, let hint):
                        continuation.yield(
                            .approval(
                                BrowserAskApproval(
                                    id: id, summary: label, site: "", toolName: "secret_input",
                                    kind: .action, detail: hint)))
                    case .workspaceBound(let path, let created):
                        knownWorkspacePath = path
                        continuation.yield(.workspaceBound(path: path, created: created))
                    case .completed(let finalText):
                        continuation.yield(.completed(finalText))
                        liveStreamFinished = true
                        return
                    case .failed(let message):
                        continuation.yield(.failed(message))
                        liveStreamFinished = true
                        return
                    case .stopped:
                        continuation.yield(.stopped)
                        liveStreamFinished = true
                        return
                    }
                }
            }
        } else {
            liveTask = nil
        }
        defer { liveTask?.cancel() }

        while !Task.isCancelled && !liveStreamFinished {
            if !sawLiveFrame {
                let (text, last, isStreaming) = Self.reply(to: request.prompt, in: detail)
                if text != reply {
                    reply = text
                    continuation.yield(.reply(text, messageID: last?.id))
                }
                if let used = last?.memoryReceipts, used != receipts {
                    receipts = used
                    continuation.yield(.memoryUsed(spaceID: nil, receipts: used.map(Self.receipt)))
                }
                let currentApprovals = last?.pendingApprovals ?? []
                if currentApprovals != pendingApprovals {
                    pendingApprovals = currentApprovals
                    continuation.yield(.approvalsSynced(currentApprovals.map(Self.approval)))
                }
                let currentActionReceipts = last?.actionReceipts ?? []
                if currentActionReceipts != actionReceipts {
                    actionReceipts = currentActionReceipts
                    continuation.yield(.actionReceiptsSynced(currentActionReceipts.map(Self.actionReceipt)))
                }
                if let workspace = detail.session.workspacePath, workspace != knownWorkspacePath {
                    knownWorkspacePath = workspace
                    continuation.yield(.workspacePathSynced(workspace))
                }
                if !isStreaming, !detail.session.isRunning, let last {
                    continuation.yield(Self.outcome(of: last))
                    return
                }
            }
            try? await Task.sleep(for: sawLiveFrame ? .seconds(2) : Self.pollInterval)
            guard !liveStreamFinished else { return }
            do {
                detail = try await bridge.call(host) { try await $0.fetchChatSession(sessionID) }
                lastAnswer = .now
                if sawLiveFrame, !detail.session.isRunning, let last = Self.reply(to: request.prompt, in: detail).1 {
                    continuation.yield(Self.outcome(of: last))
                    return
                }
            } catch {
                if ContinuousClock.now - lastAnswer < Self.silenceLimit { continue }
                continuation.yield(.failed(error.localizedDescription))
                return
            }
        }
    }

    func stop(threadID: UUID, turnID: UUID, remoteSessionID: UUID?, hostDeviceID: UUID?) async {
        guard let host = hostDeviceID, let session = remoteSessionID else { return }
        _ = try? await bridge.call(host) { try await $0.stopChatSession(session) }
    }

    func answer(approvalID: UUID, allowed: Bool, hostDeviceID: UUID?) async {
        guard let host = hostDeviceID else { return }
        try? await bridge.call(host) { try await $0.respondApproval(approvalID: approvalID, approved: allowed) }
    }

    func answerWorkspace(
        approvalID: UUID, allowed: Bool, chosenWorkspacePath: String?, hostDeviceID: UUID?
    ) async {
        guard let host = hostDeviceID else { return }
        try? await bridge.call(host) {
            try await $0.respondApproval(
                approvalID: approvalID, approved: allowed, chosenWorkspacePath: chosenWorkspacePath)
        }
    }

    func memoryReceipts(sessionID: UUID, hostDeviceID: UUID) async -> [UUID: [BrowserAskMemoryReceipt]]? {
        guard let detail = try? await bridge.call(hostDeviceID, { try await $0.fetchChatSession(sessionID) })
        else { return nil }
        let replies = detail.messages.filter { $0.role == "assistant" }
        return Dictionary(
            replies.map { ($0.id, ($0.memoryReceipts ?? []).map(Self.receipt)) }, uniquingKeysWith: { _, last in last })
    }

    func shutdown() async {
        await bridge.closeAll()
    }

    /// How the Mac's turn ended, as its last reply says: failed with the
    /// Mac's reason, stopped, or done. A Mac that predates the outcome says
    /// neither, so its turns read as done.
    private static func outcome(of reply: RemoteChatMessage) -> BrowserAskEvent {
        if let message = reply.errorMessage { return .failed(message) }
        return reply.wasStopped == true ? .stopped : .completed(nil)
    }

    /// A memory note the Mac's agent received. Its Space is the Mac's, so
    /// the turn names none and this device's vault is never touched for it.
    private static func receipt(_ receipt: RemoteChatMemoryReceipt) -> BrowserAskMemoryReceipt {
        BrowserAskMemoryReceipt(
            id: receipt.id, title: receipt.title, filePath: receipt.filePath, scopeLabel: receipt.scopeLabel,
            matchReason: receipt.matchReason, score: receipt.score, excerpt: receipt.excerpt,
            tokenCost: receipt.tokenCost)
    }

    private static func approval(_ approval: RemoteChatApproval) -> BrowserAskApproval {
        BrowserAskApproval(
            id: approval.id, summary: approval.summary, site: approval.site, toolName: approval.toolName,
            kind: BrowserAskApproval.Kind(rawValue: approval.kind) ?? .action,
            candidatePath: approval.candidatePath, detail: approval.detail)
    }

    private static func actionReceipt(_ receipt: RemoteChatActionReceipt) -> BrowserAskActionReceipt {
        BrowserAskActionReceipt(
            id: receipt.id, outcome: BrowserAskActionReceipt.Outcome(rawValue: receipt.outcome) ?? .allowed,
            summary: receipt.summary, detail: receipt.detail, folderPath: receipt.folderPath,
            timestamp: receipt.timestamp)
    }

    /// The Mac's reply to the last time `prompt` was sent: the assistant
    /// messages after it, the last one, and whether any still streams.
    private static func reply(
        to prompt: String, in detail: RemoteChatSessionDetail
    ) -> (String, RemoteChatMessage?, Bool) {
        let messages = detail.messages
        let start =
            messages.lastIndex { $0.role == "user" && $0.text == prompt }
            ?? messages.lastIndex { $0.role == "user" }
        let after = start.map { messages[messages.index(after: $0)...] } ?? messages[...]
        let replies = after.filter { $0.role == "assistant" }
        return (
            replies.map(\.text).joined(separator: "\n\n"), replies.last, replies.contains(where: \.isStreaming)
        )
    }
}
