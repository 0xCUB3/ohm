import Foundation
import OhmCore
import Synchronization

// MARK: - Authenticated LinkSession & Single Authorization Choke Point

/// Authenticated RPC session layered directly over `SecureChannel`.
/// Every incoming `LinkCall` passes through ONE single authorization choke point (`DeviceLinkGate`)
/// before dispatching to a modular `LinkCapability`.
public actor LinkSession {
    // MARK: - Types

    private final class CallCancelState: Sendable {
        private let state = Mutex((cancelled: false, finished: false))
        var isCancelled: Bool { state.withLock { $0.cancelled } }
        func markCancelledIfActive() -> Bool {
            state.withLock { current in
                current.cancelled = true
                return !current.finished
            }
        }
        func markFinished() { state.withLock { $0.finished = true } }
    }

    private struct StatusKey: Hashable {
        let capability: String
        let sessionID: UUID
        let kind: String
    }

    private struct EventSubscriber {
        let capability: String
        let sessionID: UUID?
        var ordered: [LinkStreamEvent] = []
        var orderedHead = 0
        var status: [StatusKey: LinkStreamEvent] = [:]
        var statusOrder: [StatusKey] = []
        var waiter: CheckedContinuation<LinkStreamEvent?, Never>?
        var isFinished = false

        mutating func enqueue(_ event: LinkStreamEvent, isReplaceable: Bool, maxOrdered: Int) {
            guard !isFinished else { return }
            if let waiter {
                self.waiter = nil
                return waiter.resume(returning: event)
            }
            if isReplaceable {
                let key = StatusKey(capability: event.capability, sessionID: event.sessionID, kind: event.kind)
                if status[key] == nil { statusOrder.append(key) }
                status[key] = event
            } else if ordered.count - orderedHead < maxOrdered {
                ordered.append(event)
            }
        }

        mutating func pop() -> LinkStreamEvent? {
            if orderedHead < ordered.count {
                let event = ordered[orderedHead]
                orderedHead += 1
                if orderedHead >= 32, orderedHead * 2 >= ordered.count {
                    ordered.removeFirst(orderedHead)
                    orderedHead = 0
                }
                return event
            }
            return statusOrder.isEmpty ? nil : status.removeValue(forKey: statusOrder.removeFirst())
        }

        mutating func finish() {
            isFinished = true
            ordered.removeAll()
            orderedHead = 0
            status.removeAll()
            statusOrder.removeAll()
            let pending = waiter
            waiter = nil
            pending?.resume(returning: nil)
        }
    }

    // MARK: - Static Variables

    private static let maxConcurrentCalls = 16
    private static let maxConcurrentControlCalls = 16
    private static let maxEventBuffer = 256
    private static let replaceableEventKinds: Set<String> = ["sync.changed", RemoteAgentStreamEvent.chatsChangedKind]
    private static let controlMethods: Set<String> = ["stop", "answerApproval", "answer"]

    // MARK: - Variables

    public let channel: SecureChannel
    public nonisolated var remoteHost: String? { channel.remoteHost }
    public private(set) var gate: DeviceLinkGate
    private var capabilities: [String: any LinkCapability] = [:]
    private var pendingReplies: [UUID: CheckedContinuation<LinkReply, Error>] = [:]
    private var pendingTimeouts: [UUID: Task<Void, Never>] = [:]
    private var pendingSends: [UUID: Task<Void, Never>] = [:]
    /// Callers of `answersPing(within:)` waiting for the peer to say anything.
    private var signsOfLife: [UUID: CheckedContinuation<Bool, Never>] = [:]
    private var inFlightCallTasks: [UUID: Task<Void, Never>] = [:]
    private var regularInFlightCallIDs: Set<UUID> = []
    private var controlInFlightCallIDs: Set<UUID> = []
    private var eventSubscribers: [UUID: EventSubscriber] = [:]
    private var receiveTask: Task<Void, Never>?
    private var onClosed: (@Sendable () async -> Void)?
    private var isClosed = false

    public var isOpen: Bool { !isClosed }
    public var isPeerRevoked: Bool { gate.peerRevoked }
    private var effectiveScope: DeviceLinkScope {
        gate.grantedScope == 3 ? .fullControl : gate.grantedScope == 2 ? .approve : .tabsOnly
    }

    // MARK: - Initializers

    public init(channel: SecureChannel, grantedScope: DeviceLinkScope, onClosed: (@Sendable () async -> Void)? = nil) {
        (self.channel, self.onClosed) = (channel, onClosed)
        var initialGate = DeviceLinkGate()
        _ = initialGate.attemptPairing(codeMatches: true, initialScope: grantedScope.rank)
        self.gate = initialGate
    }

    // MARK: - Actions - Lifecycle

    public func register(_ capability: any LinkCapability) { capabilities[capability.id] = capability }
    public func updateScope(_ newScope: DeviceLinkScope) { gate.updateScope(newScope: newScope.rank) }

    /// Starts the receive loop for incoming RPC calls and replies.
    public func start() {
        guard receiveTask == nil, !isClosed else { return }
        receiveTask = Task { [weak self] in await self?.runReceiveLoop() }
    }

    /// Instant one-click revoke: marks the gate revoked, notifies peer best-effort, cancels all pending calls, and closes the pipe.
    public func revokeAndClose(reason: String = "Revoked by host") async {
        gate.revokePeer()
        try? await channel.send(.goodbye(reason: reason))
        await close()
    }

    private static func cancelAll(_ tasks: inout [UUID: Task<Void, Never>]) {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
    }

    public func close() async {
        guard !isClosed else { return }
        isClosed = true
        receiveTask?.cancel()
        receiveTask = nil
        Self.cancelAll(&inFlightCallTasks)
        regularInFlightCallIDs.removeAll()
        controlInFlightCallIDs.removeAll()
        Self.cancelAll(&pendingTimeouts)
        Self.cancelAll(&pendingSends)
        for cont in pendingReplies.values { cont.resume(throwing: DeviceLinkError.transportClosed) }
        pendingReplies.removeAll()
        for cont in signsOfLife.values { cont.resume(returning: false) }
        signsOfLife.removeAll()
        let subscribers = eventSubscribers
        eventSubscribers.removeAll()
        for var sub in subscribers.values { sub.finish() }
        let closedCallback = onClosed
        onClosed = nil
        await channel.close()
        await closedCallback?()
    }

    // MARK: - Actions - Calls & Events

    private func requireOpen() throws {
        guard !gate.peerRevoked else { throw DeviceLinkError.peerRevoked }
        guard !isClosed else { throw DeviceLinkError.transportClosed }
    }

    /// Sends a typed RPC call to the remote peer and awaits its authenticated reply.
    public func invoke(
        capability: String, method: String, payload: Data = Data(), timeoutSeconds: Double = 10.0
    ) async throws -> LinkReply {
        try requireOpen()
        let call = LinkCall(capability: capability, method: method, payload: payload)
        let cancelState = CallCancelState()
        defer { cancelState.markFinished() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                guard !cancelState.isCancelled, !Task.isCancelled else {
                    return cont.resume(throwing: CancellationError())
                }
                do { try requireOpen() } catch { return cont.resume(throwing: error) }
                pendingReplies[call.callID] = cont
                pendingTimeouts[call.callID] = Task { [weak self] in
                    guard (try? await Task.sleep(for: .seconds(timeoutSeconds))) != nil else { return }
                    await self?.failPendingCall(id: call.callID, error: DeviceLinkError.timeout)
                }
                pendingSends[call.callID] = Task { [weak self] in
                    do { try await self?.channel.send(.call(call)) } catch {
                        await self?.failPendingCall(id: call.callID, error: error)
                    }
                }
            }
        } onCancel: {
            guard cancelState.markCancelledIfActive() else { return }
            Task { await self.failPendingCall(id: call.callID, error: CancellationError()) }
        }
    }

    /// Whether the peer is still there, which a peer too busy to answer a call in time is and one that went away
    /// isn't. Any frame from it counts, and one with nothing else to send answers the ping at once.
    public func answersPing(within limit: Duration = .seconds(2)) async -> Bool {
        guard !isClosed, !gate.peerRevoked else { return false }
        let id = UUID()
        let timeout = Task { [weak self] in
            try await Task.sleep(for: limit)
            await self?.settleSignOfLife(id, isAlive: false)
        }
        defer { timeout.cancel() }
        return await withCheckedContinuation { continuation in
            signsOfLife[id] = continuation
            Task { [weak self] in
                guard (try? await self?.channel.send(.ping(Date()))) == nil else { return }
                await self?.settleSignOfLife(id, isAlive: false)
            }
        }
    }

    private func settleSignOfLife(_ id: UUID, isAlive: Bool) {
        signsOfLife.removeValue(forKey: id)?.resume(returning: isAlive)
    }

    /// Sends a live server-pushed streaming event frame to the remote peer when authorized by `DeviceLinkGate`.
    public func emit(event: LinkStreamEvent, requiredScope: DeviceLinkScope = .tabsOnly) async throws {
        try requireOpen()
        guard gate.authorizeCapability(requiredScope: requiredScope.rank, targetIsPrivate: false) else { return }
        try await channel.send(.event(event))
    }

    /// Subscribes to live server-pushed `LinkStreamEvent` frames for `capability` (optionally scoped to `sessionID`).
    /// Replaceable status events coalesce in place; ordered chat and RPC events are bounded to `maxEventBuffer`.
    public func subscribeEvents(capability: String, sessionID: UUID? = nil) -> AsyncStream<LinkStreamEvent> {
        subscribeEvents(capability: capability, sessionID: sessionID, subscriberID: UUID())
    }

    public func subscribeEvents(capability: String, sessionID: UUID?, subscriberID: UUID) -> AsyncStream<
        LinkStreamEvent
    > {
        guard eventSubscribers[subscriberID] == nil, !isClosed, !gate.peerRevoked else {
            return AsyncStream { $0.finish() }
        }
        eventSubscribers[subscriberID] = EventSubscriber(capability: capability, sessionID: sessionID)
        return AsyncStream(
            unfolding: { [weak self] in await self?.nextEvent(for: subscriberID) },
            onCancel: { [weak self] in Task { await self?.removeSubscriber(id: subscriberID) } })
    }

    private func nextEvent(for subscriberID: UUID) async -> LinkStreamEvent? {
        guard var sub = eventSubscribers[subscriberID] else { return nil }
        if let event = sub.pop() {
            eventSubscribers[subscriberID] = sub
            return event
        }
        if sub.isFinished || isClosed {
            eventSubscribers.removeValue(forKey: subscriberID)
            return nil
        }
        return await withCheckedContinuation { continuation in
            guard var current = eventSubscribers[subscriberID], !current.isFinished, !isClosed else {
                return continuation.resume(returning: nil)
            }
            current.waiter = continuation
            eventSubscribers[subscriberID] = current
        }
    }

    public func removeSubscriber(id: UUID) {
        if var sub = eventSubscribers.removeValue(forKey: id) { sub.finish() }
    }

    private func failPendingCall(id: UUID, error: Error) {
        pendingTimeouts.removeValue(forKey: id)?.cancel()
        pendingSends.removeValue(forKey: id)?.cancel()
        pendingReplies.removeValue(forKey: id)?.resume(throwing: error)
    }

    private func runReceiveLoop() async {
        while !Task.isCancelled && !isClosed {
            do {
                let message = try await channel.receive()
                if !signsOfLife.isEmpty {
                    let waiters = signsOfLife
                    signsOfLife.removeAll(keepingCapacity: true)
                    for cont in waiters.values { cont.resume(returning: true) }
                }
                switch message {
                case .call(let call):
                    await dispatchIncomingCall(call)
                case .reply(let reply):
                    pendingTimeouts.removeValue(forKey: reply.callID)?.cancel()
                    pendingSends.removeValue(forKey: reply.callID)
                    pendingReplies.removeValue(forKey: reply.callID)?.resume(returning: reply)
                case .event(let event):
                    let isReplaceable = Self.replaceableEventKinds.contains(event.kind)
                    var index = eventSubscribers.startIndex
                    while index != eventSubscribers.endIndex {
                        if eventSubscribers.values[index].capability == event.capability,
                            eventSubscribers.values[index].sessionID == nil
                                || eventSubscribers.values[index].sessionID == event.sessionID
                        {
                            eventSubscribers.values[index].enqueue(
                                event, isReplaceable: isReplaceable, maxOrdered: Self.maxEventBuffer)
                        }
                        eventSubscribers.formIndex(after: &index)
                    }
                case .ping(let date):
                    try await channel.send(.pong(date))
                case .pong, .link:
                    break
                case .goodbye:
                    gate.revokePeer()
                    return await close()
                }
            } catch {
                return await close()
            }
        }
    }

    /// Control calls run in their own bounded slot pool so a slow request never blocks
    /// `stop`, `answerApproval`, `answer`, `approvals.respond`, or `takeover.*`.
    private static func isControlCall(_ call: LinkCall) -> Bool {
        controlMethods.contains(call.method)
            || (call.capability == "approvals" && call.method == "respond")
            || (call.capability == ScreenShareWire.capabilityID && ["update", "stop", "cancel"].contains(call.method))
            || (call.capability == TakeoverWire.capabilityID
                && (call.method == "update" || call.method == "stop" || call.method == "submitCode"))
    }

    private func dispatchIncomingCall(_ call: LinkCall) async {
        guard !isClosed, inFlightCallTasks[call.callID] == nil else { return }
        let isControl = Self.isControlCall(call)
        let hasSlot =
            isControl
            ? controlInFlightCallIDs.count < Self.maxConcurrentControlCalls
            : regularInFlightCallIDs.count < Self.maxConcurrentCalls
        guard hasSlot else {
            return await sendReply(
                .failure(callID: call.callID, message: "Too many concurrent requests."), forCallID: call.callID)
        }
        if isControl {
            controlInFlightCallIDs.insert(call.callID)
        } else {
            regularInFlightCallIDs.insert(call.callID)
        }
        inFlightCallTasks[call.callID] = Task { [weak self] in await self?.serveAndReply(call) }
    }

    private func serveAndReply(_ call: LinkCall) async {
        defer {
            inFlightCallTasks.removeValue(forKey: call.callID)
            regularInFlightCallIDs.remove(call.callID)
            controlInFlightCallIDs.remove(call.callID)
        }
        guard !isClosed, !Task.isCancelled else { return }
        let reply = await handleIncomingCall(call)
        guard !isClosed, !Task.isCancelled else { return }
        await sendReply(reply, forCallID: call.callID)
    }

    private func sendReply(_ reply: LinkReply, forCallID callID: UUID) async {
        do {
            try await channel.send(.reply(reply))
        } catch DeviceLinkError.frameTooLarge {
            let fallback = LinkReply.failure(callID: callID, message: "Response exceeded transport frame limit.")
            if (try? await channel.send(.reply(fallback))) == nil { await close() }
        } catch {
            await close()
        }
    }

    /// Single authorization choke point for EVERY remote RPC.
    private func handleIncomingCall(_ call: LinkCall) async -> LinkReply {
        guard let handler = capabilities[call.capability] else {
            return .failure(
                callID: call.callID, message: DeviceLinkError.unknownCapability(call.capability).localizedDescription)
        }
        let required = handler.minimumScope(for: call.method)
        let granted = effectiveScope
        guard gate.authorizeCapability(requiredScope: required.rank, targetIsPrivate: false) else {
            let error: DeviceLinkError =
                gate.peerRevoked || !gate.peerLinked
                ? .peerRevoked : .unauthorizedScope(required: required, granted: granted)
            return .failure(callID: call.callID, message: error.localizedDescription)
        }
        let peerCtx = PeerContext(
            peerID: channel.peer.deviceID, peerName: channel.peer.name, peerKind: channel.peer.kind,
            publicKeyFingerprint: channel.peer.fingerprint, effectiveScope: granted)
        do { return try await handler.serve(call, peer: peerCtx) } catch {
            return .failure(callID: call.callID, message: error.localizedDescription)
        }
    }
}

// MARK: - Shared RPC DTOs (Used by Both Client & Mac Host Capabilities)

public struct SendTabRequest: Codable, Sendable, Equatable {
    public let urlString: String
    public let title: String?

    public init(urlString: String, title: String?) { (self.urlString, self.title) = (urlString, title) }
}

public struct RemoteAskRequest: Codable, Sendable, Equatable {
    public let prompt: String
    public let activeTabURL: String?
    public let activeTabTitle: String?
    public let workspacePath: String?

    public init(
        prompt: String, activeTabURL: String? = nil, activeTabTitle: String? = nil, workspacePath: String? = nil
    ) {
        (self.prompt, self.activeTabURL, self.activeTabTitle, self.workspacePath) = (
            prompt, activeTabURL, activeTabTitle, workspacePath
        )
    }
}

public struct RemoteAskResponse: Codable, Sendable, Equatable {
    public let accepted: Bool
    public let threadLabel: String
    public let summary: String

    public init(accepted: Bool, threadLabel: String, summary: String) {
        (self.accepted, self.threadLabel, self.summary) = (accepted, threadLabel, summary)
    }
}

/// A generic pending background task keeping a hosted chat in the Waiting state.
public struct RemotePendingBackgroundTask: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: String
    public let source: String
    public let title: String
    public let startedAt: Date
    public var command: String?
    public var output: String?

    public init(
        id: String, source: String, title: String, startedAt: Date,
        command: String? = nil, output: String? = nil
    ) {
        (self.id, self.source, self.title, self.startedAt, self.command, self.output) = (
            id, source, title, startedAt, command, output
        )
    }
}

/// The chat, on the device it runs on, that gave another device's chat its task.
public struct RemoteChatOrigin: Codable, Sendable, Hashable {
    public let deviceID: UUID
    public let threadID: UUID
    public let title: String

    public init(deviceID: UUID, threadID: UUID, title: String) {
        (self.deviceID, self.threadID, self.title) = (deviceID, threadID, title)
    }
}

/// What a Mac needs to run a chat that another device's chat gave a task. The chat keeps the ID the sender gave it.
public struct RemoteChatDelegation: Codable, Sendable, Equatable {
    /// What a host says in `RemoteChatList.delegationVersion` once it honors a delegation.
    public static let version = 1

    public let parentThreadID: UUID
    public let delegatedFrom: RemoteChatOrigin
    public let delegatedTaskID: UUID
    public let title: String
    public let delegatedRole: String?
    /// Whether the chat works in a new worktree of its folder's repository, off what its origin has.
    public let usesWorktree: Bool
    /// Exact 40-char base commit SHA synchronized via `git.syncBase` (nil from older peers).
    public let baseCommit: String?
    /// Namespaced ref under `refs/ohm/results/` where the coordinator imports result commits.
    public let resultRef: String?

    public init(
        from origin: RemoteChatOrigin, taskID: UUID, title: String, role: String? = nil, usesWorktree: Bool = false,
        baseCommit: String? = nil, resultRef: String? = nil
    ) {
        (parentThreadID, delegatedFrom, delegatedTaskID) = (origin.threadID, origin, taskID)
        (self.title, delegatedRole, self.usesWorktree) = (title, role, usesWorktree)
        (self.baseCommit, self.resultRef) = (baseCommit, resultRef)
    }
}

public struct RemoteChatSessionSummary: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: UUID
    public let title: String
    public let spaceName: String
    public fileprivate(set) var preview: String
    public let modelLabel: String?
    public let workspaceName: String?
    public let workspacePath: String?
    public var updatedAt: Date
    public let isRunning: Bool
    public let messageCount: Int
    public let spaceID: UUID?
    public var providerID: String?
    public var modelID: String?
    public var effortID: String?
    public var tabID: UUID?
    public var isPinned: Bool?
    public var settledAt: Date?
    public var isUnread: Bool?
    /// True for chats in a Space requiring unlock, keeping words off a locked screen.
    public var takesUnlocking: Bool?
    /// True when the chat exists but the host withholds its details (e.g., locked Space).
    public var isWithheld: Bool?
    /// True when the host took no message and has no such chat for it, only the reason to show. Never set in a list.
    public var wasRefused: Bool?
    /// True while waiting for a local private secret prompt on the host Mac.
    public var hasPendingSecretPrompt: Bool?
    /// The question the chat waits on, which a device that may approve can answer.
    public var pendingQuestion: UserQuestionRequest?
    /// Parent chat ID when this session is a delegated subagent.
    public var parentThreadID: UUID?
    /// The chat on another device that gave this one its task.
    public var delegatedFrom: RemoteChatOrigin?
    public var delegatedTaskID: UUID?
    /// Short role description for a delegated subagent.
    public var delegatedRole: String?
    /// True when the parent turn is idle and waiting on active subagents or background jobs.
    public var isWaitingForBackgroundWork: Bool?
    /// Earliest timestamp from which the chat has been waiting on active background work.
    public var waitingSince: Date?
    /// True when a hidden delegated child subagent currently awaits approval or private input.
    public var hasChildPendingApproval: Bool?
    /// Generic pending background items (schedules, watches, timers) keeping this chat waiting.
    public var pendingBackgroundTasks: [RemotePendingBackgroundTask]?
    /// The chat of the same host that this one was forked from.
    public var forkedFromThreadID: UUID?
    /// Whether an agent rather than the person chose the chat's folder, which bounds what the chat may do there.
    public var isFolderAgents: Bool?
    /// The furthest the chat may go on its own, and how deep it is among subagents, which hold for its forks as well.
    public var delegatedTrustCeiling: TrustDialMode?
    public var delegatedDepth: Int?
    /// The turns a rewind took out of the chat, for a device that keeps a copy of it to drop (nil from older hosts).
    public var rewoundTurnIDs: [UUID]?
    /// Deterministic content revision over the session's messages (nil from older hosts).
    public var sessionRevision: Int?
    /// The last live frame of the running turn that a snapshot of the chat already tells of. Never set in a list.
    public var streamSequence: Int?

    public init(
        id: UUID, title: String, spaceName: String, preview: String, modelLabel: String? = nil,
        workspaceName: String? = nil, workspacePath: String? = nil, updatedAt: Date = Date(),
        isRunning: Bool = false, messageCount: Int = 0, spaceID: UUID? = nil
    ) {
        self.id = id
        (self.title, self.spaceName, self.preview, self.modelLabel) = (title, spaceName, preview, modelLabel)
        (self.workspaceName, self.workspacePath, self.updatedAt) = (workspaceName, workspacePath, updatedAt)
        (self.isRunning, self.messageCount, self.spaceID) = (isRunning, messageCount, spaceID)
    }
}

/// The chats a host has.
public struct RemoteChatList: Codable, Sendable, Equatable {
    public var notificationRoutingVersion: Int?
    /// Nil from a host that would run a delegated chat as one of its own, in a folder of its own choosing.
    public var delegationVersion: Int?
    /// Non-nil (>= 1) once the host honors exact-commit Git sync (`git.syncBase` / `git.fetchResult`).
    public var delegatedGitVersion: Int?
    /// Non-nil (>= 1) once the host honors out-of-band `RemoteChatSendRequest.handoffContext`.
    public var handoffContextVersion: Int?
    /// Non-nil (>= 1) once the host supports incremental session deltas and unchanged checks.
    public var deltaSyncVersion: Int?
    public var chats: [RemoteChatSessionSummary]
    /// True when omitted chats are deleted (Ohm sets this; `ohmd` knows only its own runs).
    public var isComplete: Bool
    public var spaceIDs: [UUID]
    public var folders: [ChatFolder]?
    /// Live host load telemetry (nil from older hosts).
    public var hostLoad: DeviceHostLoad?
    /// Whether the host Mac allows Remote Live Page takeover for the requesting peer (nil from older hosts).
    public var allowsRemoteTakeover: Bool?

    public init(_ chats: [RemoteChatSessionSummary], isComplete: Bool = false, spaceIDs: [UUID] = []) {
        (self.chats, self.isComplete, self.spaceIDs) = (chats, isComplete, spaceIDs)
    }

    /// Normalizes volatile load jitter so change broadcasts fire only on meaningful transitions.
    public func normalizedForChangeBroadcast() -> RemoteChatList {
        var copy = self
        copy.hostLoad = hostLoad?.broadcastKey
        return copy
    }
}

/// One memory note the host's agent received for a reply.
public struct RemoteChatMemoryReceipt: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: String
    public let title: String
    public let filePath: String
    public let scopeLabel: String
    public let matchReason: String
    public let score: Double
    public let excerpt: String
    public let tokenCost: Int

    public init(
        id: String, title: String, filePath: String, scopeLabel: String, matchReason: String, score: Double,
        excerpt: String, tokenCost: Int
    ) {
        (self.id, self.title, self.filePath, self.scopeLabel) = (id, title, filePath, scopeLabel)
        (self.matchReason, self.score, self.excerpt, self.tokenCost) = (matchReason, score, excerpt, tokenCost)
    }
}

public struct RemoteChatApproval: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: UUID
    public let summary: String
    public let site: String
    public let toolName: String
    public let kind: String
    public let candidatePath: String?
    public let detail: String?
    public let fieldDiffs: [String: String]?
    public let actionVerb: String?
    public let isUndoable: Bool?
    public let reason: String?
    public let alwaysTitle: String?
    public let signInNeed: SignInNeed?
    /// Name of the Mac app this approval is about, when it targets computer use.
    public var appName: String? = nil
    /// True when allowing this approval opens System Settings on the host Mac.
    public var opensSettings: Bool? = nil
    /// True when the host can stream a live target (never carries raw PIDs, window IDs, or tab IDs).
    public let canTakeover: Bool?

    public init(
        id: UUID, summary: String, site: String, toolName: String,
        kind: String = "action", candidatePath: String? = nil, detail: String? = nil,
        fieldDiffs: [String: String]? = nil, actionVerb: String? = nil, isUndoable: Bool? = nil,
        reason: String? = nil, alwaysTitle: String? = nil,
        signInNeed: SignInNeed? = nil, appName: String? = nil, opensSettings: Bool? = nil,
        canTakeover: Bool? = nil
    ) {
        (self.id, self.summary, self.site, self.toolName, self.kind) = (id, summary, site, toolName, kind)
        (self.candidatePath, self.detail, self.fieldDiffs) = (candidatePath, detail, fieldDiffs)
        (self.actionVerb, self.isUndoable, self.reason) = (actionVerb, isUndoable, reason)
        (self.alwaysTitle, self.signInNeed, self.canTakeover) = (alwaysTitle, signInNeed, canTakeover)
        (self.appName, self.opensSettings) = (appName, opensSettings)
    }
}

public struct RemoteChatActionReceipt: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: UUID
    public let outcome: String
    public let summary: String
    public let detail: String?
    public let folderPath: String?
    public let timestamp: Date

    public init(
        id: UUID, outcome: String, summary: String, detail: String? = nil,
        folderPath: String? = nil, timestamp: Date = Date()
    ) {
        (self.id, self.outcome, self.summary, self.detail) = (id, outcome, summary, detail)
        (self.folderPath, self.timestamp) = (folderPath, timestamp)
    }
}

/// Deterministic FNV-1a 64-bit hash for cross-process content revisions and delta checks.
private struct DeviceLinkFNV64 {
    private(set) var value: UInt64 = 14_695_981_039_346_656_037

    mutating func mix(byte: UInt8) {
        value ^= UInt64(byte)
        value &*= 1_099_511_628_211
    }

    mutating func mix(_ bytes: some Sequence<UInt8>) {
        for byte in bytes { mix(byte: byte) }
    }

    mutating func mix(_ number: UInt64) {
        var little = number.littleEndian
        withUnsafeBytes(of: &little) { mix($0) }
    }

    mutating func mix(_ value: Bool) { mix(byte: value ? 1 : 0) }

    mutating func mix(_ text: String) {
        let utf8 = text.utf8
        mix(UInt64(utf8.count))
        mix(utf8)
    }

    mutating func mix(_ optional: String?) {
        guard let optional else { return mix(byte: 0) }
        mix(byte: 1)
        mix(optional)
    }

    mutating func mix(_ id: UUID) {
        withUnsafeBytes(of: id.uuid) { mix($0) }
    }

    mutating func mix(_ date: Date) {
        mix(date.timeIntervalSinceReferenceDate.bitPattern)
    }

    mutating func mix(_ data: Data?) {
        guard let data else { return mix(byte: 0) }
        mix(byte: 1)
        mix(UInt64(data.count))
        mix(data)
    }
}

/// Identifies a cached message version on the client so a host can send only changed or added messages.
public struct RemoteChatMessageDigest: Codable, Sendable, Equatable, Hashable {
    public let id: UUID
    public let digest: UInt64

    public init(id: UUID, digest: UInt64) {
        self.id = id
        self.digest = digest
    }
}

public struct RemoteChatMessage: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: UUID
    public let role: String
    public let text: String
    public let timestamp: Date
    public let isStreaming: Bool
    public let routeLabel: String?
    public let errorMessage: String?
    public let wasStopped: Bool?
    public let memoryReceipts: [RemoteChatMemoryReceipt]?
    public let pendingApprovals: [RemoteChatApproval]?
    public let actionReceipts: [RemoteChatActionReceipt]?
    /// Opaque host archive record for the reply's turn; never read by the link layer.
    public var record: Data?

    public init(
        id: UUID = UUID(), role: String, text: String, timestamp: Date = Date(), isStreaming: Bool = false,
        routeLabel: String? = nil, errorMessage: String? = nil, wasStopped: Bool? = nil,
        memoryReceipts: [RemoteChatMemoryReceipt]? = nil, pendingApprovals: [RemoteChatApproval]? = nil,
        actionReceipts: [RemoteChatActionReceipt]? = nil
    ) {
        (self.id, self.role, self.text, self.timestamp) = (id, role, text, timestamp)
        (self.isStreaming, self.routeLabel, self.errorMessage, self.wasStopped) = (
            isStreaming, routeLabel, errorMessage, wasStopped
        )
        (self.memoryReceipts, self.pendingApprovals, self.actionReceipts) = (
            memoryReceipts, pendingApprovals, actionReceipts
        )
    }

    /// Deterministic content digest over every wire field of this message.
    public var contentDigest: UInt64 {
        var hash = DeviceLinkFNV64()
        hash.mix(id)
        hash.mix(role)
        hash.mix(text)
        hash.mix(timestamp)
        hash.mix(isStreaming)
        hash.mix(routeLabel)
        hash.mix(errorMessage)
        hash.mix(wasStopped.map { $0 ? UInt64(2) : UInt64(1) } ?? UInt64(0))
        if let memoryReceipts {
            hash.mix(byte: 1)
            hash.mix(UInt64(memoryReceipts.count))
            for item in memoryReceipts {
                hash.mix(item.id)
                hash.mix(item.title)
                hash.mix(item.filePath)
                hash.mix(item.scopeLabel)
                hash.mix(item.matchReason)
                hash.mix(item.score.bitPattern)
                hash.mix(item.excerpt)
                hash.mix(UInt64(bitPattern: Int64(item.tokenCost)))
            }
        } else {
            hash.mix(byte: 0)
        }
        if let pendingApprovals {
            hash.mix(byte: 1)
            hash.mix(UInt64(pendingApprovals.count))
            for item in pendingApprovals {
                hash.mix(item.id)
                hash.mix(item.summary)
                hash.mix(item.site)
                hash.mix(item.toolName)
                hash.mix(item.kind)
                hash.mix(item.candidatePath)
                hash.mix(item.detail)
                hash.mix(item.actionVerb)
                hash.mix(item.isUndoable.map { $0 ? UInt64(2) : UInt64(1) } ?? UInt64(0))
                hash.mix(item.reason)
                hash.mix(item.alwaysTitle)
                hash.mix(item.appName)
                hash.mix(item.opensSettings.map { $0 ? UInt64(2) : UInt64(1) } ?? UInt64(0))
                hash.mix(item.canTakeover.map { $0 ? UInt64(2) : UInt64(1) } ?? UInt64(0))
                if let diffs = item.fieldDiffs {
                    hash.mix(byte: 1)
                    hash.mix(UInt64(diffs.count))
                    for key in diffs.keys.sorted() {
                        hash.mix(key)
                        hash.mix(diffs[key])
                    }
                } else {
                    hash.mix(byte: 0)
                }
                if let signIn = item.signInNeed, let encoded = try? DeviceLinkCodec.encode(signIn) {
                    hash.mix(encoded)
                } else {
                    hash.mix(byte: 0)
                }
            }
        } else {
            hash.mix(byte: 0)
        }
        if let actionReceipts {
            hash.mix(byte: 1)
            hash.mix(UInt64(actionReceipts.count))
            for item in actionReceipts {
                hash.mix(item.id)
                hash.mix(item.outcome)
                hash.mix(item.summary)
                hash.mix(item.detail)
                hash.mix(item.folderPath)
                hash.mix(item.timestamp)
            }
        } else {
            hash.mix(byte: 0)
        }
        hash.mix(record)
        return hash.value
    }
}

public struct RemoteChatSessionDetail: Codable, Sendable, Equatable {
    public static let defaultMaxEncodedBytes = 2 * 1024 * 1024
    private static let truncationMarker = "\n… [truncated for transport]"

    public let session: RemoteChatSessionSummary
    public let messages: [RemoteChatMessage]
    /// True when the client's requested `sinceRevision` or message digests already match the host.
    public var unchanged: Bool?
    /// True when `messages` holds only added or changed messages rather than the full transcript.
    public var isIncremental: Bool?
    /// Message IDs removed on the host when `isIncremental == true`.
    public var removedMessageIDs: [UUID]?

    /// Whether each reply has its turn's ID, as Ohm's do and `ohmd`'s don't. A prompt alone can't tell a turn from an
    /// earlier one that said the same.
    public var namesTurns: Bool { messages.contains { $0.role == "assistant" && $0.record != nil } }

    public init(
        session: RemoteChatSessionSummary, messages: [RemoteChatMessage],
        unchanged: Bool? = nil, isIncremental: Bool? = nil, removedMessageIDs: [UUID]? = nil
    ) {
        self.session = session
        self.messages = messages
        self.unchanged = unchanged
        self.isIncremental = isIncremental
        self.removedMessageIDs = removedMessageIDs
    }

    public func messageDigests() -> [RemoteChatMessageDigest] {
        messages.map { RemoteChatMessageDigest(id: $0.id, digest: $0.contentDigest) }
    }

    public static func revision(of digests: [RemoteChatMessageDigest]) -> Int {
        var hash = DeviceLinkFNV64()
        hash.mix(UInt64(digests.count))
        for item in digests {
            hash.mix(item.id)
            hash.mix(item.digest)
        }
        return Int(truncatingIfNeeded: hash.value & UInt64(Int.max))
    }

    /// Returns a copy whose JSON encoding stays within `maxEncodedBytes` (safely below
    /// `NWConnectionPipe.maxFrameBytes` after envelope and AEAD overhead). Drops oldest
    /// messages first while retaining the newest message, then sheds bulky optional details
    /// and truncates `text` on Unicode scalar boundaries if a single message is still oversized.
    public func boundedForTransport(maxEncodedBytes: Int = defaultMaxEncodedBytes) -> RemoteChatSessionDetail {
        if unchanged == true { return self }
        let encoder = DeviceLinkCodec.encoder
        func fits(_ value: RemoteChatSessionDetail) -> Bool {
            ((try? encoder.encode(value).count) ?? Int.max) <= maxEncodedBytes
        }
        guard maxEncodedBytes > 0, !fits(self) else { return self }

        var boundedSession = session
        boundedSession.preview = String(session.preview.prefix(160))
        var bareSession = session
        bareSession.preview = ""
        let clampedSelf = RemoteChatSessionDetail(
            session: boundedSession, messages: messages, unchanged: unchanged,
            isIncremental: isIncremental, removedMessageIDs: removedMessageIDs)
        if fits(clampedSelf) { return clampedSelf }
        guard let last = messages.last else {
            return RemoteChatSessionDetail(
                session: bareSession, messages: [], unchanged: unchanged,
                isIncremental: isIncremental, removedMessageIDs: removedMessageIDs)
        }

        if fits(
            RemoteChatSessionDetail(
                session: boundedSession, messages: [last], unchanged: unchanged,
                isIncremental: isIncremental, removedMessageIDs: removedMessageIDs))
        {
            let count = Self.largestFit(in: 1...messages.count) {
                fits(
                    RemoteChatSessionDetail(
                        session: boundedSession, messages: Array(messages.suffix($0)), unchanged: unchanged,
                        isIncremental: isIncremental, removedMessageIDs: removedMessageIDs))
            }
            return RemoteChatSessionDetail(
                session: boundedSession, messages: Array(messages.suffix(count)), unchanged: unchanged,
                isIncremental: isIncremental, removedMessageIDs: removedMessageIDs)
        }

        let originalText = last.text
        var memoryReceipts = last.memoryReceipts
        var pendingApprovals = last.pendingApprovals
        var actionReceipts = last.actionReceipts
        func build(
            _ targetSession: RemoteChatSessionSummary = boundedSession, text: String,
            routeLabel: String? = last.routeLabel, errorMessage: String? = last.errorMessage
        ) -> RemoteChatSessionDetail {
            RemoteChatSessionDetail(
                session: targetSession,
                messages: [
                    RemoteChatMessage(
                        id: last.id, role: last.role, text: text, timestamp: last.timestamp,
                        isStreaming: last.isStreaming, routeLabel: routeLabel, errorMessage: errorMessage,
                        wasStopped: last.wasStopped, memoryReceipts: memoryReceipts,
                        pendingApprovals: pendingApprovals, actionReceipts: actionReceipts)
                ],
                unchanged: unchanged, isIncremental: isIncremental, removedMessageIDs: removedMessageIDs)
        }
        func fittedTruncatedText() -> RemoteChatSessionDetail? {
            let full = build(text: originalText)
            if fits(full) { return full }
            guard fits(build(text: Self.truncationMarker)) else { return nil }
            let offset = Self.largestFit(in: 0...originalText.utf8.count) { mid in
                let end = Self.unicodeScalarBoundary(in: originalText, utf8Offset: mid)
                return fits(build(text: String(originalText[..<end]) + Self.truncationMarker))
            }
            let end = Self.unicodeScalarBoundary(in: originalText, utf8Offset: offset)
            return build(text: String(originalText[..<end]) + Self.truncationMarker)
        }

        // Truncate reply text first so pending approval details and diffs survive whenever possible.
        for stage in 0...3 {
            switch stage {
            case 1:
                guard memoryReceipts != nil else { continue }
                memoryReceipts = nil
            case 2:
                guard let receipts = actionReceipts else { continue }
                actionReceipts = receipts.map {
                    .init(
                        id: $0.id, outcome: $0.outcome, summary: $0.summary,
                        folderPath: $0.folderPath, timestamp: $0.timestamp)
                }
            case 3:
                guard let approvals = pendingApprovals else { continue }
                pendingApprovals = approvals.map {
                    .init(
                        id: $0.id, summary: $0.summary, site: $0.site, toolName: $0.toolName, kind: $0.kind,
                        candidatePath: $0.candidatePath, actionVerb: $0.actionVerb, isUndoable: $0.isUndoable,
                        reason: $0.reason, alwaysTitle: $0.alwaysTitle, signInNeed: $0.signInNeed,
                        appName: $0.appName, opensSettings: $0.opensSettings, canTakeover: $0.canTakeover)
                }
            default: break
            }
            if let fitted = fittedTruncatedText() { return fitted }
        }

        let emptyText = build(text: "")
        if fits(emptyText) { return emptyText }
        actionReceipts = nil
        pendingApprovals = nil
        let stripped = build(text: "", routeLabel: nil, errorMessage: nil)
        return fits(stripped) ? stripped : build(bareSession, text: "", routeLabel: nil, errorMessage: nil)
    }

    private static func largestFit(in range: ClosedRange<Int>, fits: (Int) -> Bool) -> Int {
        var (low, high) = (range.lowerBound, range.upperBound)
        while low < high {
            let mid = (low + high + 1) / 2
            if fits(mid) { low = mid } else { high = mid - 1 }
        }
        return low
    }

    private static func unicodeScalarBoundary(in string: String, utf8Offset: Int) -> String.Index {
        let utf8 = string.utf8
        var index = utf8.index(utf8.startIndex, offsetBy: min(max(0, utf8Offset), utf8.count))
        while index > utf8.startIndex && index.samePosition(in: string.unicodeScalars) == nil {
            index = utf8.index(before: index)
        }
        return index.samePosition(in: string.unicodeScalars) ?? string.startIndex
    }
}

public struct RemoteAccessUpgradeResponse: Codable, Sendable, Equatable {
    public let approved: Bool
    public let grantedScope: DeviceLinkScope
    public let message: String?

    public init(approved: Bool, grantedScope: DeviceLinkScope, message: String? = nil) {
        (self.approved, self.grantedScope, self.message) = (approved, grantedScope, message)
    }
}

public struct RemoteChatSessionRequest: Codable, Sendable, Equatable {
    public let sessionID: UUID
    public let turnID: String?
    public let sinceRevision: Int?
    public let knownMessageDigests: [RemoteChatMessageDigest]?

    public init(
        sessionID: UUID, turnID: String? = nil, sinceRevision: Int? = nil,
        knownMessageDigests: [RemoteChatMessageDigest]? = nil
    ) {
        self.sessionID = sessionID
        self.turnID = turnID
        self.sinceRevision = sinceRevision
        self.knownMessageDigests = knownMessageDigests
    }
}

/// Asks a Mac what one step of a chat ran, changed or found.
public struct RemoteStepWorkRequest: Codable, Sendable, Equatable {
    public let sessionID: UUID
    public let workID: UUID

    public init(sessionID: UUID, workID: UUID) { (self.sessionID, self.workID) = (sessionID, workID) }
}

public struct RemoteChatChangeRequest: Codable, Sendable, Equatable {
    public let sessionID: UUID
    public let change: ChatChange

    public init(sessionID: UUID, change: ChatChange) { (self.sessionID, self.change) = (sessionID, change) }
}

public struct RemoteFolderChangeRequest: Codable, Sendable, Equatable {
    public let path: String
    public let settings: ChatFolderSettings

    public init(path: String, settings: ChatFolderSettings) { (self.path, self.settings) = (path, settings) }
}

/// An image attachment carried inline with a remote prompt (such as an iPad scratch pad drawing).
public struct RemoteChatAttachment: Codable, Sendable, Equatable {
    public static let maxCount = 4
    public static let maxBytes = 1024 * 1024
    public static let maxTotalBytes = 2 * 1024 * 1024
    public static let allowedMimeTypes: Set<String> = ["image/png", "image/jpeg"]
    private static let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    private static let jpegSignature = Data([0xFF, 0xD8, 0xFF])

    public let id: UUID
    public let filename: String
    public let mimeType: String
    public let data: Data

    public init(id: UUID = UUID(), filename: String, mimeType: String, data: Data) {
        (self.id, self.filename, self.mimeType, self.data) = (id, filename, mimeType, data)
    }

    public var hasValidContent: Bool {
        guard !data.isEmpty, data.count <= Self.maxBytes, Self.allowedMimeTypes.contains(mimeType) else { return false }
        return data.starts(with: mimeType == "image/png" ? Self.pngSignature : Self.jpegSignature)
    }

    public var sanitizedFilename: String {
        let base = (filename as NSString).lastPathComponent
            .replacingOccurrences(of: "/", with: "").replacingOccurrences(of: "\\", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let isJPEG = mimeType == "image/jpeg"
        guard !base.isEmpty, base != ".", base != ".." else { return isJPEG ? "Handwriting.jpg" : "Handwriting.png" }
        let ext = (base as NSString).pathExtension.lowercased()
        let requiredExt = isJPEG ? ["jpg", "jpeg"] : ["png"]
        return requiredExt.contains(ext) ? base : "\(base).\(requiredExt[0])"
    }

    public static func areValid(_ attachments: [RemoteChatAttachment]) -> Bool {
        guard attachments.count <= maxCount else { return false }
        var total = 0
        for attachment in attachments {
            guard attachment.hasValidContent else { return false }
            total += attachment.data.count
            guard total <= maxTotalBytes else { return false }
        }
        return true
    }
}

public struct RemoteChatSideContext: Codable, Sendable, Equatable {
    public let chatID: UUID
    public let spaceIDs: [UUID]
    public let excerpt: String

    public init(chatID: UUID, spaceIDs: [UUID], excerpt: String) {
        (self.chatID, self.spaceIDs, self.excerpt) = (chatID, spaceIDs, excerpt)
    }
}

public struct RemoteChatSendRequest: Codable, Sendable, Equatable {
    public let sessionID: UUID?
    public let prompt: String
    public let steer: Bool
    public let activeTabURL: String?
    public let activeTabTitle: String?
    public let workspacePath: String?
    public let clearWorkspace: Bool
    public let turnID: String?
    public let providerID: String?
    public let modelID: String?
    public let effortID: String?
    public let takenOutPages: [String]?
    public let spaceID: UUID?
    public let quotes: [ChatQuote]?
    public let sideContext: RemoteChatSideContext?
    public let supportsHandwriting: Bool?
    public let attachments: [RemoteChatAttachment]?
    public let trustDial: TrustDialMode?
    public let delegatedDepth: Int?
    public let delegation: RemoteChatDelegation?
    public let isOffloaded: Bool?
    /// The sender's `AskCompactionLimit`, in tokens.
    public let compactLimit: Int?
    /// The tabs attached to the message, the page it is about first, while they are open on the sender.
    public let attachedTabs: [RemoteChatAttachedTab]?
    /// Prior-conversation history carried out-of-band so `prompt` stays the clean user message.
    public let handoffContext: String?
    /// True when the receiving Mac should run this thread without listing it in sidebars, shells, or peer lists.
    public let isEphemeralOffload: Bool?
    /// The host's chat that this new one was forked from, whose limits hold for it. A host without it refuses.
    public let forkedFromSessionID: UUID?

    public init(
        sessionID: UUID? = nil, prompt: String, steer: Bool = false, activeTabURL: String? = nil,
        activeTabTitle: String? = nil, workspacePath: String? = nil, clearWorkspace: Bool = false,
        turnID: String? = nil, providerID: String? = nil, modelID: String? = nil, effortID: String? = nil,
        takenOutPages: [String]? = nil, spaceID: UUID? = nil, quotes: [ChatQuote]? = nil,
        sideContext: RemoteChatSideContext? = nil,
        supportsHandwriting: Bool? = nil, attachments: [RemoteChatAttachment]? = nil,
        trustDial: TrustDialMode? = nil, delegatedDepth: Int? = nil, delegation: RemoteChatDelegation? = nil,
        isOffloaded: Bool? = nil, compactLimit: Int? = nil, attachedTabs: [RemoteChatAttachedTab]? = nil,
        handoffContext: String? = nil, isEphemeralOffload: Bool? = nil, forkedFromSessionID: UUID? = nil
    ) {
        (self.sessionID, self.prompt, self.steer) = (sessionID, prompt, steer)
        (self.activeTabURL, self.activeTabTitle, self.workspacePath) = (activeTabURL, activeTabTitle, workspacePath)
        (self.clearWorkspace, self.turnID, self.providerID) = (clearWorkspace, turnID, providerID)
        (self.modelID, self.effortID, self.takenOutPages) = (modelID, effortID, takenOutPages)
        (self.spaceID, self.quotes, self.sideContext, self.supportsHandwriting, self.attachments) = (
            spaceID, quotes, sideContext, supportsHandwriting, attachments
        )
        (self.trustDial, self.delegatedDepth, self.isOffloaded) = (trustDial, delegatedDepth, isOffloaded)
        (self.delegation, self.compactLimit, self.attachedTabs) = (delegation, compactLimit, attachedTabs)
        (self.handoffContext, self.isEphemeralOffload) = (handoffContext, isEphemeralOffload)
        self.forkedFromSessionID = forkedFromSessionID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try c.decodeIfPresent(UUID.self, forKey: .sessionID)
        prompt = try c.decode(String.self, forKey: .prompt)
        steer = try c.decodeIfPresent(Bool.self, forKey: .steer) ?? false
        activeTabURL = try c.decodeIfPresent(String.self, forKey: .activeTabURL)
        activeTabTitle = try c.decodeIfPresent(String.self, forKey: .activeTabTitle)
        workspacePath = try c.decodeIfPresent(String.self, forKey: .workspacePath)
        clearWorkspace = try c.decodeIfPresent(Bool.self, forKey: .clearWorkspace) ?? false
        turnID = try c.decodeIfPresent(String.self, forKey: .turnID)
        providerID = try c.decodeIfPresent(String.self, forKey: .providerID)
        modelID = try c.decodeIfPresent(String.self, forKey: .modelID)
        effortID = try c.decodeIfPresent(String.self, forKey: .effortID)
        takenOutPages = try c.decodeIfPresent([String].self, forKey: .takenOutPages)
        spaceID = try c.decodeIfPresent(UUID.self, forKey: .spaceID)
        quotes = try c.decodeIfPresent([ChatQuote].self, forKey: .quotes)
        sideContext = try c.decodeIfPresent(RemoteChatSideContext.self, forKey: .sideContext)
        supportsHandwriting = try c.decodeIfPresent(Bool.self, forKey: .supportsHandwriting)
        attachments = try c.decodeIfPresent([RemoteChatAttachment].self, forKey: .attachments)
        trustDial = try c.decodeIfPresent(TrustDialMode.self, forKey: .trustDial)
        delegatedDepth = try c.decodeIfPresent(Int.self, forKey: .delegatedDepth)
        delegation = try c.decodeIfPresent(RemoteChatDelegation.self, forKey: .delegation)
        isOffloaded = try c.decodeIfPresent(Bool.self, forKey: .isOffloaded)
        compactLimit = try c.decodeIfPresent(Int.self, forKey: .compactLimit)
        attachedTabs = try c.decodeIfPresent([RemoteChatAttachedTab].self, forKey: .attachedTabs)
        handoffContext = try c.decodeIfPresent(String.self, forKey: .handoffContext)
        isEphemeralOffload = try c.decodeIfPresent(Bool.self, forKey: .isEphemeralOffload)
        forkedFromSessionID = try c.decodeIfPresent(UUID.self, forKey: .forkedFromSessionID)
    }
}

/// What the person answered, on another device, to the question a chat waits on.
public struct RemoteQuestionAnswerRequest: Codable, Sendable, Equatable {
    public let requestID: UUID
    public let response: UserQuestionResponse

    public init(requestID: UUID, response: UserQuestionResponse) {
        (self.requestID, self.response) = (requestID, response)
    }
}

public struct RemoteApprovalDecisionRequest: Codable, Sendable, Equatable {
    public let approvalID: UUID
    public let approved: Bool
    public let always: Bool
    public let chosenWorkspacePath: String?
    public let signedAt: Date

    public init(
        approvalID: UUID, approved: Bool, always: Bool = false, chosenWorkspacePath: String? = nil,
        signedAt: Date = Date()
    ) {
        (self.approvalID, self.approved, self.always) = (approvalID, approved, always)
        (self.chosenWorkspacePath, self.signedAt) = (chosenWorkspacePath, signedAt)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        approvalID = try c.decode(UUID.self, forKey: .approvalID)
        approved = try c.decode(Bool.self, forKey: .approved)
        always = try c.decodeIfPresent(Bool.self, forKey: .always) ?? false
        chosenWorkspacePath = try c.decodeIfPresent(String.self, forKey: .chosenWorkspacePath)
        signedAt = try c.decodeIfPresent(Date.self, forKey: .signedAt) ?? Date()
    }
}

public struct RemoteAgentStreamFrame: Sendable, Equatable {
    public let sessionID: UUID
    public let turnID: String?
    public let sequence: Int?
    public let event: RemoteAgentStreamEvent

    public init(sessionID: UUID, turnID: String? = nil, sequence: Int? = nil, event: RemoteAgentStreamEvent) {
        (self.sessionID, self.turnID, self.sequence, self.event) = (sessionID, turnID, sequence, event)
    }
}

public enum RemoteAgentStreamEvent: Codable, Sendable, Equatable {
    case textDelta(String)
    case reasoningDelta(String)
    case modelResolved(String)
    case toolCallStarted(id: String, toolName: String)
    case toolCallDetail(id: String, detail: String, kind: String? = nil, intent: String? = nil)
    case toolCallFinished(id: String, isError: Bool)
    case toolCallWork(id: String, AgentStepWork)
    case toolCallOutput(id: String, String)
    case approvalRequired(RemoteChatApproval)
    case completed(finalText: String?)
    case failed(message: String)
    case stopped

    public static let capabilityID = "agents"
    public static let wireKind = "agent.stream"
    public static let chatsChangedKind = "chats.changed"

    public func toLinkEvent(sessionID: UUID, turnID: String? = nil, sequence: Int? = nil) throws -> LinkStreamEvent {
        LinkStreamEvent(
            capability: Self.capabilityID, sessionID: sessionID, kind: Self.wireKind,
            payload: try DeviceLinkCodec.encode(self), turnID: turnID, sequence: sequence)
    }

    public static func decode(from event: LinkStreamEvent) -> RemoteAgentStreamEvent? {
        guard event.capability == Self.capabilityID, event.kind == Self.wireKind else { return nil }
        return try? DeviceLinkCodec.decode(RemoteAgentStreamEvent.self, from: event.payload)
    }

    public static func decodeFrame(from event: LinkStreamEvent) -> RemoteAgentStreamFrame? {
        decode(from: event).map {
            RemoteAgentStreamFrame(
                sessionID: event.sessionID, turnID: event.turnID, sequence: event.sequence, event: $0)
        }
    }
}

/// Thin ergonomic client facade used by both OhmMac and OhmMobile over any `LinkSession`.
public struct DeviceLinkClient: Sendable {
    // MARK: - Variables

    private let session: LinkSession
    public var isPeerRevoked: Bool { get async { await session.isPeerRevoked } }

    // MARK: - Initializers

    public init(session: LinkSession) { self.session = session }

    // MARK: - Actions - Core

    public func close() async { await session.close() }

    private func invokeOK(
        _ capability: String, _ method: String, payload: Data = Data(), timeout: Double = 10.0
    ) async throws -> Data {
        let reply = try await session.invoke(
            capability: capability, method: method, payload: payload, timeoutSeconds: timeout)
        guard reply.ok else {
            throw DeviceLinkError.requestFailed(reply.errorMessage ?? "\(capability).\(method) failed")
        }
        return reply.payload
    }

    func call<R: Decodable>(_ capability: String, _ method: String, timeout: Double = 10.0) async throws -> R {
        try DeviceLinkCodec.decode(R.self, from: try await invokeOK(capability, method, timeout: timeout))
    }

    package func call<B: Encodable, R: Decodable>(
        _ capability: String, _ method: String, _ body: B, timeout: Double = 10.0
    ) async throws -> R {
        try DeviceLinkCodec.decode(
            R.self,
            from: try await invokeOK(capability, method, payload: try DeviceLinkCodec.encode(body), timeout: timeout))
    }

    func send<B: Encodable>(
        _ capability: String, _ method: String, _ body: B, timeout: Double = 10.0
    ) async throws {
        _ = try await invokeOK(capability, method, payload: try DeviceLinkCodec.encode(body), timeout: timeout)
    }

    private func callBool(_ method: String, sessionID: UUID, turnID: String? = nil) async throws -> Bool {
        let payload = try await invokeOK(
            "agents", method,
            payload: try DeviceLinkCodec.encode(RemoteChatSessionRequest(sessionID: sessionID, turnID: turnID)))
        return (try? DeviceLinkCodec.decode(Bool.self, from: payload)) ?? true
    }

    func mapEvents<T: Sendable>(
        capability: String, sessionID: UUID? = nil,
        bufferingPolicy: AsyncStream<T>.Continuation.BufferingPolicy = .unbounded,
        transform: @escaping @Sendable (LinkStreamEvent) -> T?
    ) async -> AsyncStream<T> {
        let raw = await session.subscribeEvents(capability: capability, sessionID: sessionID)
        return AsyncStream(bufferingPolicy: bufferingPolicy) { continuation in
            let task = Task {
                for await frame in raw {
                    if let value = transform(frame) { continuation.yield(value) }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Streams live `RemoteAgentStreamFrame` payloads (including optional `turnID` and `sequence`)
    /// pushed from the host for `sessionID` (or all sessions if nil).
    public func subscribeAgentFrames(sessionID: UUID? = nil) async -> AsyncStream<RemoteAgentStreamFrame> {
        await mapEvents(capability: RemoteAgentStreamEvent.capabilityID, sessionID: sessionID) {
            RemoteAgentStreamEvent.decodeFrame(from: $0)
        }
    }

    // MARK: - Actions - Tabs & Agents

    public func listShareableTabs() async throws -> [ShareableTab] { try await call("tabs", "list") }
    public func sendTab(urlString: String, title: String?) async throws {
        try await send("tabs", "send", SendTabRequest(urlString: urlString, title: title))
    }
    public func runRemoteAsk(_ req: RemoteAskRequest) async throws -> RemoteAskResponse {
        try await call("agents", "run", req)
    }
    public func listChatSessions() async throws -> RemoteChatList { try await call("agents", "sessions") }
    public func fetchChatSession(
        _ sessionID: UUID, sinceRevision: Int? = nil,
        knownMessageDigests: [RemoteChatMessageDigest]? = nil
    ) async throws -> RemoteChatSessionDetail {
        try await call(
            "agents", "session",
            RemoteChatSessionRequest(
                sessionID: sessionID, sinceRevision: sinceRevision, knownMessageDigests: knownMessageDigests))
    }
    public func fetchStepWork(_ workID: UUID, in sessionID: UUID) async throws -> AgentStepWork {
        try await call("agents", "work", RemoteStepWorkRequest(sessionID: sessionID, workID: workID))
    }
    public func fetchFile(_ request: ChatFileRequest) async throws -> ChatFilePiece {
        try await call("agents", "file", request, timeout: 30.0)
    }
    public func sendChatMessage(_ req: RemoteChatSendRequest) async throws -> RemoteChatSessionDetail {
        try await call("agents", "send", req)
    }
    public func changeChat(_ sessionID: UUID, _ change: ChatChange) async throws {
        try await send("agents", "change", RemoteChatChangeRequest(sessionID: sessionID, change: change))
    }
    public func changeFolder(_ path: String, _ settings: ChatFolderSettings) async throws {
        try await send("agents", "changeFolder", RemoteFolderChangeRequest(path: path, settings: settings))
    }
    public func browseFolders(_ request: FolderBrowseRequest) async throws -> FolderListing {
        try await call("agents", "browseFolders", request, timeout: 20.0)
    }
    @discardableResult
    public func tellRoutes(_ routes: [LinkRoute] = []) async throws -> [LinkRoute] {
        let data = try DeviceLinkCodec.encode(routes)
        let reply = try await session.invoke(capability: "agents", method: "routes", payload: data)
        guard !reply.payload.isEmpty,
            let peerRoutes = try? DeviceLinkCodec.decode([LinkRoute].self, from: reply.payload)
        else { return [] }
        return Array(peerRoutes.lazy.filter(\.staysInOwnNetworks).prefix(8))
    }
    public func moveChat(_ request: ChatMoveRequest) async throws -> ChatMoveAnswer {
        try await call("agents", "moveChat", request, timeout: 3_600)
    }
    public func takeChat(_ arrival: ChatMoveArrival) async throws -> ChatMoveAnswer {
        try await call("agents", "takeChat", arrival, timeout: 3_600)
    }
    public func sendPiece(_ piece: ChatMovePiece) async throws {
        try await send("agents", "movePiece", piece, timeout: 60)
    }
    public func reportPresence(_ report: DevicePresenceReport) async throws {
        try await send(AgentNotificationEvent.capability, AgentNotificationEvent.presenceMethod, report, timeout: 5)
    }

    public func acknowledge(_ receipt: AgentNotificationReceipt) async throws {
        try await send(AgentNotificationEvent.capability, AgentNotificationEvent.receiptMethod, receipt, timeout: 5)
    }

    public func viewChat(_ sessionID: UUID?) async throws {
        let data = try DeviceLinkCodec.encode(sessionID)
        _ = try await session.invoke(capability: "agents", method: "view", payload: data)
    }
    public func revokeLease(sessionID: UUID) async throws -> Bool {
        try await callBool("revokeLease", sessionID: sessionID)
    }
    public func restoreLease(sessionID: UUID) async throws -> Bool {
        try await callBool("restoreLease", sessionID: sessionID)
    }
    public func subscribeChatsChanged() async -> AsyncStream<Void> {
        await mapEvents(capability: RemoteAgentStreamEvent.capabilityID, bufferingPolicy: .bufferingNewest(1)) {
            $0.kind == RemoteAgentStreamEvent.chatsChangedKind ? () : nil
        }
    }
    public func stopChatSession(_ sessionID: UUID, turnID: String? = nil) async throws -> Bool {
        try await callBool("stop", sessionID: sessionID, turnID: turnID)
    }
    public func requestAskAccess(timeoutSeconds: Double = 65.0) async throws -> RemoteAccessUpgradeResponse {
        try await call("agents", "requestAccess", timeout: timeoutSeconds)
    }
    public func fetchProviderSettings(forceRefresh: Bool = false) async throws -> RemoteProviderSettingsSnapshot {
        try await call("agents", "settings", RemoteProviderSettingsRequest(forceRefresh: forceRefresh), timeout: 6.0)
    }
    public func writeChatTitle(_ request: ChatTitleRequest) async throws -> String? {
        try await call("agents", "title", request, timeout: 40.0)
    }
    public func updateProviderSettings(_ patch: RemoteProviderSettingsPatch) async throws
        -> RemoteProviderSettingsSnapshot
    {
        try await call("agents", "updateSettings", patch, timeout: patch == patch.withoutPermissions ? 10.0 : 65.0)
    }
    public func respondApproval(
        approvalID: UUID, approved: Bool, always: Bool = false, chosenWorkspacePath: String? = nil
    ) async throws {
        try await send(
            "approvals", "respond",
            RemoteApprovalDecisionRequest(
                approvalID: approvalID, approved: approved, always: always, chosenWorkspacePath: chosenWorkspacePath))
    }
    public func answerQuestion(_ requestID: UUID, with response: UserQuestionResponse) async throws {
        try await send("approvals", "answer", RemoteQuestionAnswerRequest(requestID: requestID, response: response))
    }

    // MARK: - Actions - Peer Sync

    public func channelAuthState() async -> (authenticated: Bool, pinned: Bool) {
        let (isOpen, isRevoked) = (await session.isOpen, await session.isPeerRevoked)
        let auth = isOpen && !isRevoked && !session.channel.peer.fingerprint.isEmpty
        return (auth, auth && !session.channel.peer.publicKeyData.isEmpty)
    }
    public func fetchSyncManifest(
        cursor: Int = 0, limit: Int = PeerSyncEngine.defaultManifestPageSize, known: UUID? = nil,
        takes: Set<String>? = nil
    ) async throws -> PeerSyncManifestResponse {
        let req = PeerSyncManifestRequest(cursor: cursor, limit: limit, known: known, takes: takes)
        let reply = try await session.invoke(
            capability: "sync", method: "manifest", payload: try DeviceLinkCodec.encode(req), timeoutSeconds: 15.0)
        // The first question of an exchange, which only a device whose sync is off turns down.
        guard reply.ok else { throw PeerSyncError.refused }
        return try DeviceLinkCodec.decode(PeerSyncManifestResponse.self, from: reply.payload)
    }
    public func pullSyncRecords(keys: [PeerSyncRecordKey]) async throws -> PeerSyncPullResponse {
        try await call("sync", "pull", PeerSyncPullRequest(keys: keys), timeout: 20.0)
    }
    public func pushSyncRecords(_ records: [PeerSyncRecord]) async throws -> PeerSyncPushResponse {
        try await call("sync", "push", PeerSyncPushRequest(records: records), timeout: 20.0)
    }
    public func stopSync() async throws {
        _ = try await session.invoke(capability: "sync", method: "stop", payload: Data(), timeoutSeconds: 5.0)
    }
    public func subscribeSyncChanged() async -> AsyncStream<Void> {
        await mapEvents(capability: "sync") { $0.kind == "sync.changed" ? () : nil }
    }
}
