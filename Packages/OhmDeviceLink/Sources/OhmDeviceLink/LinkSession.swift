import Foundation
import OhmCore

// MARK: - Authenticated LinkSession & Single Authorization Choke Point

/// Authenticated RPC session layered directly over `SecureChannel`.
/// Every incoming `LinkCall` passes through ONE single authorization choke point (`DeviceLinkGate`)
/// before dispatching to a modular `LinkCapability`.
public actor LinkSession {
    private final class CallCancelState: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private var finished = false

        func markCancelledIfActive() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            cancelled = true
            return !finished
        }

        func isCancelled() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }

        func markFinished() {
            lock.lock()
            defer { lock.unlock() }
            finished = true
        }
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
                waiter.resume(returning: event)
                return
            }
            if isReplaceable {
                let key = StatusKey(capability: event.capability, sessionID: event.sessionID, kind: event.kind)
                if status[key] == nil { statusOrder.append(key) }
                status[key] = event
                return
            }
            if ordered.count - orderedHead < maxOrdered {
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
            if !statusOrder.isEmpty {
                let key = statusOrder.removeFirst()
                return status.removeValue(forKey: key)
            }
            return nil
        }

        mutating func finish() {
            isFinished = true
            ordered.removeAll()
            orderedHead = 0
            status.removeAll()
            statusOrder.removeAll()
            if let waiter {
                self.waiter = nil
                waiter.resume(returning: nil)
            }
        }
    }

    private static let maxConcurrentCalls = 16
    private static let maxConcurrentControlCalls = 16
    private static let maxEventBuffer = 256
    private static let replaceableEventKinds: Set<String> = ["sync.changed", RemoteAgentStreamEvent.chatsChangedKind]
    private static let controlMethods: Set<String> = ["stop", "answerApproval", "answer"]

    public let channel: SecureChannel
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
        switch gate.grantedScope {
        case 3: .fullControl
        case 2: .approve
        default: .tabsOnly
        }
    }

    public init(
        channel: SecureChannel, grantedScope: DeviceLinkScope, onClosed: (@Sendable () async -> Void)? = nil
    ) {
        self.channel = channel
        self.onClosed = onClosed
        var g = DeviceLinkGate()
        _ = g.attemptPairing(codeMatches: true, initialScope: grantedScope.rank)
        self.gate = g
    }

    public func register(_ capability: any LinkCapability) { capabilities[capability.id] = capability }
    public func updateScope(_ newScope: DeviceLinkScope) { gate.updateScope(newScope: newScope.rank) }

    /// Starts the receive loop for incoming RPC calls and replies.
    public func start() {
        guard receiveTask == nil, !isClosed else { return }
        receiveTask = Task { [weak self] in await self?.runReceiveLoop() }
    }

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
                guard !cancelState.isCancelled(), !Task.isCancelled else {
                    cont.resume(throwing: CancellationError())
                    return
                }
                guard !gate.peerRevoked else {
                    cont.resume(throwing: DeviceLinkError.peerRevoked)
                    return
                }
                guard !isClosed else {
                    cont.resume(throwing: DeviceLinkError.transportClosed)
                    return
                }
                pendingReplies[call.callID] = cont
                pendingTimeouts[call.callID] = Task { [weak self] in
                    guard (try? await Task.sleep(for: .seconds(timeoutSeconds))) != nil else { return }
                    await self?.failPendingCall(id: call.callID, error: DeviceLinkError.timeout)
                }
                pendingSends[call.callID] = Task { [weak self] in
                    do {
                        try await self?.channel.send(.call(call))
                    } catch {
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
        let subscriberID = UUID()
        guard !isClosed, !gate.peerRevoked else {
            return AsyncStream { $0.finish() }
        }
        eventSubscribers[subscriberID] = EventSubscriber(capability: capability, sessionID: sessionID)
        return AsyncStream(
            unfolding: { [weak self] in
                guard let self else { return nil }
                return await self.nextEvent(for: subscriberID)
            },
            onCancel: { [weak self] in
                Task { await self?.removeSubscriber(id: subscriberID) }
            })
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
                continuation.resume(returning: nil)
                return
            }
            current.waiter = continuation
            eventSubscribers[subscriberID] = current
        }
    }

    private func removeSubscriber(id: UUID) {
        if var sub = eventSubscribers.removeValue(forKey: id) { sub.finish() }
    }

    /// Instant one-click revoke: marks the gate revoked, notifies peer best-effort, cancels all pending calls, and closes the pipe.
    public func revokeAndClose(reason: String = "Revoked by host") async {
        gate.revokePeer()
        try? await channel.send(.goodbye(reason: reason))
        await close()
    }

    public func close() async {
        guard !isClosed else { return }
        isClosed = true
        receiveTask?.cancel()
        receiveTask = nil
        for task in inFlightCallTasks.values { task.cancel() }
        inFlightCallTasks.removeAll()
        regularInFlightCallIDs.removeAll()
        controlInFlightCallIDs.removeAll()
        for task in pendingTimeouts.values { task.cancel() }
        pendingTimeouts.removeAll()
        for task in pendingSends.values { task.cancel() }
        pendingSends.removeAll()
        for cont in pendingReplies.values { cont.resume(throwing: DeviceLinkError.transportClosed) }
        pendingReplies.removeAll()
        for id in Array(signsOfLife.keys) { settleSignOfLife(id, isAlive: false) }
        for var sub in eventSubscribers.values { sub.finish() }
        eventSubscribers.removeAll()
        let closedCallback = onClosed
        onClosed = nil
        await channel.close()
        await closedCallback?()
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
                for id in Array(signsOfLife.keys) { settleSignOfLife(id, isAlive: true) }
                switch message {
                case .call(let call):
                    await dispatchIncomingCall(call)
                case .reply(let reply):
                    pendingTimeouts.removeValue(forKey: reply.callID)?.cancel()
                    pendingSends.removeValue(forKey: reply.callID)
                    pendingReplies.removeValue(forKey: reply.callID)?.resume(returning: reply)
                case .event(let event):
                    let isReplaceable = Self.replaceableEventKinds.contains(event.kind)
                    for id in Array(eventSubscribers.keys) {
                        guard var sub = eventSubscribers[id],
                            sub.capability == event.capability,
                            sub.sessionID == nil || sub.sessionID == event.sessionID
                        else { continue }
                        sub.enqueue(event, isReplaceable: isReplaceable, maxOrdered: Self.maxEventBuffer)
                        eventSubscribers[id] = sub
                    }
                case .ping(let date):
                    try await channel.send(.pong(date))
                case .pong, .link:
                    break
                case .goodbye:
                    gate.revokePeer()
                    await close()
                    return
                }
            } catch {
                await close()
                return
            }
        }
    }

    /// Dispatches incoming RPC calls concurrently (bounded and tracked by `callID`) so a slow
    /// request never blocks control calls (`stop`, `answerApproval`, `answer`, `approvals.respond`,
    /// `takeover.update`, `takeover.stop`), `ping`, or `goodbye`, while `.event` frames stay strictly
    /// ordered on the receive loop.
    private static func isControlCall(_ call: LinkCall) -> Bool {
        controlMethods.contains(call.method)
            || (call.capability == "approvals" && call.method == "respond")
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
            await sendReply(
                .failure(callID: call.callID, message: "Too many concurrent requests."), forCallID: call.callID)
            return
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
        do {
            return try await handler.serve(call, peer: peerCtx)
        } catch {
            return .failure(callID: call.callID, message: error.localizedDescription)
        }
    }
}

// MARK: - Shared RPC DTOs (Used by Both Client & Mac Host Capabilities)

public struct SendTabRequest: Codable, Sendable, Equatable {
    public let urlString: String
    public let title: String?

    public init(urlString: String, title: String?) {
        self.urlString = urlString
        self.title = title
    }
}

public struct RemoteAskRequest: Codable, Sendable, Equatable {
    public let prompt: String
    public let activeTabURL: String?
    public let activeTabTitle: String?
    public let workspacePath: String?

    public init(
        prompt: String, activeTabURL: String? = nil, activeTabTitle: String? = nil, workspacePath: String? = nil
    ) {
        self.prompt = prompt
        self.activeTabURL = activeTabURL
        self.activeTabTitle = activeTabTitle
        self.workspacePath = workspacePath
    }
}

public struct RemoteAskResponse: Codable, Sendable, Equatable {
    public let accepted: Bool
    public let threadLabel: String
    public let summary: String

    public init(accepted: Bool, threadLabel: String, summary: String) {
        self.accepted = accepted
        self.threadLabel = threadLabel
        self.summary = summary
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
    /// The Space the host keeps the chat in. Nil for none, and from a host that predates it.
    public let spaceID: UUID?
    public var providerID: String?
    public var modelID: String?
    public var effortID: String?
    /// The tab the chat's agent works in, which synced devices know by the same ID.
    public var tabID: UUID?
    public var isPinned: Bool?
    public var settledAt: Date?
    public var isUnread: Bool?
    /// Whether the chat is in a Space that takes unlocking, so its words stay off a locked screen.
    public var takesUnlocking: Bool?
    /// Whether the chat is there and the host won't show it now, as in a locked Space. Nothing else about it is said.
    public var isWithheld: Bool?
    /// Nonsecret indicator that the chat is currently waiting for a local private secret prompt on the host Mac.
    public var hasPendingSecretPrompt: Bool?

    public init(
        id: UUID, title: String, spaceName: String, preview: String, modelLabel: String? = nil,
        workspaceName: String? = nil, workspacePath: String? = nil, updatedAt: Date = Date(),
        isRunning: Bool = false, messageCount: Int = 0, spaceID: UUID? = nil
    ) {
        self.id = id
        self.title = title
        self.spaceName = spaceName
        self.preview = preview
        self.modelLabel = modelLabel
        self.workspaceName = workspaceName
        self.workspacePath = workspacePath
        self.updatedAt = updatedAt
        self.isRunning = isRunning
        self.messageCount = messageCount
        self.spaceID = spaceID
    }
}

/// The chats a host has.
public struct RemoteChatList: Codable, Sendable, Equatable {
    public var chats: [RemoteChatSessionSummary]
    /// Whether a chat not listed is gone. Ohm says so; its daemon knows only the chats it runs itself.
    public var isComplete: Bool
    /// The Spaces a chat may start in there now.
    public var spaceIDs: [UUID]
    /// The folders those chats work in. Nil from a host that predates them.
    public var folders: [ChatFolder]?
    /// Live host load telemetry. Nil from older hosts.
    public var hostLoad: DeviceHostLoad?

    public init(_ chats: [RemoteChatSessionSummary], isComplete: Bool = false, spaceIDs: [UUID] = []) {
        self.chats = chats
        self.isComplete = isComplete
        self.spaceIDs = spaceIDs
    }

    /// Copy normalizing volatile load jitter (`loadRatio`, `sampledAt`) so change broadcasts
    /// fire only on meaningful load transitions.
    public func normalizedForChangeBroadcast() -> RemoteChatList {
        var copy = self
        copy.hostLoad = hostLoad?.broadcastKey
        return copy
    }
}

/// One memory note the host's agent received for a reply, as the paired
/// device shows it under Memory Used.
public struct RemoteChatMemoryReceipt: Identifiable, Codable, Sendable, Equatable, Hashable {
    /// The note's block ID.
    public let id: String
    public let title: String
    /// The note's path inside the host's memory vault.
    public let filePath: String
    public let scopeLabel: String
    /// Why the note matched the turn, ready to show.
    public let matchReason: String
    public let score: Double
    /// The exact text the agent received.
    public let excerpt: String
    public let tokenCost: Int

    public init(
        id: String, title: String, filePath: String, scopeLabel: String, matchReason: String, score: Double,
        excerpt: String, tokenCost: Int
    ) {
        self.id = id
        self.title = title
        self.filePath = filePath
        self.scopeLabel = scopeLabel
        self.matchReason = matchReason
        self.score = score
        self.excerpt = excerpt
        self.tokenCost = tokenCost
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
    /// Why the person is asked. Nil from an older Mac.
    public let reason: String?
    /// What a yes that lasts is called, such as “Always Allow Notes”, when the Mac takes one.
    public let alwaysTitle: String?
    /// Typed human-only sign-in need (e.g., `.code`, `.check`, `.consent`, `.account`, `.page`).
    public let signInNeed: SignInNeed?
    /// Whether the host can stream a live interactive target for this approval.
    /// Never carries raw PIDs, window IDs, or tab IDs.
    public let canTakeover: Bool?

    public init(
        id: UUID, summary: String, site: String, toolName: String,
        kind: String = "action", candidatePath: String? = nil, detail: String? = nil,
        fieldDiffs: [String: String]? = nil, actionVerb: String? = nil, isUndoable: Bool? = nil,
        reason: String? = nil, alwaysTitle: String? = nil,
        signInNeed: SignInNeed? = nil, canTakeover: Bool? = nil
    ) {
        self.reason = reason
        self.alwaysTitle = alwaysTitle
        self.signInNeed = signInNeed
        self.canTakeover = canTakeover
        self.id = id
        self.summary = summary
        self.site = site
        self.toolName = toolName
        self.kind = kind
        self.candidatePath = candidatePath
        self.detail = detail
        self.fieldDiffs = fieldDiffs
        self.actionVerb = actionVerb
        self.isUndoable = isUndoable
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
        self.id = id
        self.outcome = outcome
        self.summary = summary
        self.detail = detail
        self.folderPath = folderPath
        self.timestamp = timestamp
    }
}

public struct RemoteChatMessage: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: UUID
    public let role: String
    public let text: String
    public let timestamp: Date
    public let isStreaming: Bool
    public let routeLabel: String?
    /// Why the host's turn for this reply failed, or nil when it didn't.
    /// Optional on the wire, so a host or client that predates it still
    /// decodes the message.
    public let errorMessage: String?
    /// Whether the host's turn for this reply was stopped before it
    /// finished. Nil from a host that predates it.
    public let wasStopped: Bool?
    /// The memory notes the host's agent received for this reply. Nil when
    /// it used none, and from a host that predates it.
    public let memoryReceipts: [RemoteChatMemoryReceipt]?
    /// Pending approvals awaiting review on the host for this reply.
    public let pendingApprovals: [RemoteChatApproval]?
    /// Confirmed factual receipts for resolved actions and bound workspaces.
    public let actionReceipts: [RemoteChatActionReceipt]?
    /// The reply's turn as the host's own archive keeps it, its steps and page included, without the words the
    /// messages already carry. The link never reads it. Nil from a host that predates it.
    public var record: Data?

    public init(
        id: UUID = UUID(), role: String, text: String, timestamp: Date = Date(), isStreaming: Bool = false,
        routeLabel: String? = nil, errorMessage: String? = nil, wasStopped: Bool? = nil,
        memoryReceipts: [RemoteChatMemoryReceipt]? = nil, pendingApprovals: [RemoteChatApproval]? = nil,
        actionReceipts: [RemoteChatActionReceipt]? = nil
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.timestamp = timestamp
        self.isStreaming = isStreaming
        self.routeLabel = routeLabel
        self.errorMessage = errorMessage
        self.wasStopped = wasStopped
        self.memoryReceipts = memoryReceipts
        self.pendingApprovals = pendingApprovals
        self.actionReceipts = actionReceipts
    }
}

public struct RemoteChatSessionDetail: Codable, Sendable, Equatable {
    public static let defaultMaxEncodedBytes = 2 * 1024 * 1024
    private static let truncationMarker = "\n… [truncated for transport]"

    public let session: RemoteChatSessionSummary
    public let messages: [RemoteChatMessage]

    public init(session: RemoteChatSessionSummary, messages: [RemoteChatMessage]) {
        self.session = session
        self.messages = messages
    }

    /// Returns a copy whose JSON encoding stays within `maxEncodedBytes` (safely below
    /// `NWConnectionPipe.maxFrameBytes` after envelope and AEAD overhead). Drops oldest
    /// messages first while retaining the newest message, then sheds bulky optional details
    /// and truncates `text` on Unicode scalar boundaries if a single message is still oversized.
    public func boundedForTransport(maxEncodedBytes: Int = defaultMaxEncodedBytes) -> RemoteChatSessionDetail {
        let encoder = DeviceLinkCodec.encoder
        func fits(_ value: RemoteChatSessionDetail) -> Bool {
            ((try? encoder.encode(value).count) ?? Int.max) <= maxEncodedBytes
        }
        guard maxEncodedBytes > 0, !fits(self) else { return self }

        var boundedSession = session
        boundedSession.preview = String(session.preview.prefix(160))
        var bareSession = session
        bareSession.preview = ""
        let clampedSelf = RemoteChatSessionDetail(session: boundedSession, messages: messages)
        if fits(clampedSelf) { return clampedSelf }
        guard let last = messages.last else { return RemoteChatSessionDetail(session: bareSession, messages: []) }

        if fits(RemoteChatSessionDetail(session: boundedSession, messages: [last])) {
            let count = Self.largestFit(in: 1...messages.count) {
                fits(RemoteChatSessionDetail(session: boundedSession, messages: Array(messages.suffix($0))))
            }
            return RemoteChatSessionDetail(session: boundedSession, messages: Array(messages.suffix(count)))
        }

        let originalText = last.text
        var memoryReceipts = last.memoryReceipts
        var pendingApprovals = last.pendingApprovals
        var actionReceipts = last.actionReceipts
        func build(
            session targetSession: RemoteChatSessionSummary = boundedSession,
            text: String, routeLabel: String? = last.routeLabel, errorMessage: String? = last.errorMessage
        ) -> RemoteChatSessionDetail {
            RemoteChatSessionDetail(
                session: targetSession,
                messages: [
                    RemoteChatMessage(
                        id: last.id, role: last.role, text: text, timestamp: last.timestamp,
                        isStreaming: last.isStreaming, routeLabel: routeLabel, errorMessage: errorMessage,
                        wasStopped: last.wasStopped, memoryReceipts: memoryReceipts,
                        pendingApprovals: pendingApprovals, actionReceipts: actionReceipts)
                ])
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
        if let fitted = fittedTruncatedText() { return fitted }
        if memoryReceipts != nil {
            memoryReceipts = nil
            if let fitted = fittedTruncatedText() { return fitted }
        }
        if let receipts = actionReceipts {
            actionReceipts = receipts.map {
                RemoteChatActionReceipt(
                    id: $0.id, outcome: $0.outcome, summary: $0.summary,
                    detail: nil, folderPath: $0.folderPath, timestamp: $0.timestamp)
            }
            if let fitted = fittedTruncatedText() { return fitted }
        }
        if let approvals = pendingApprovals {
            pendingApprovals = approvals.map {
                RemoteChatApproval(
                    id: $0.id, summary: $0.summary, site: $0.site, toolName: $0.toolName,
                    kind: $0.kind, candidatePath: $0.candidatePath, detail: nil, fieldDiffs: nil,
                    actionVerb: $0.actionVerb, isUndoable: $0.isUndoable, reason: $0.reason,
                    alwaysTitle: $0.alwaysTitle, signInNeed: $0.signInNeed, canTakeover: $0.canTakeover)
            }
            if let fitted = fittedTruncatedText() { return fitted }
        }

        let emptyText = build(text: "")
        if fits(emptyText) { return emptyText }
        actionReceipts = nil
        pendingApprovals = nil
        let stripped = build(text: "", routeLabel: nil, errorMessage: nil)
        return fits(stripped) ? stripped : build(session: bareSession, text: "", routeLabel: nil, errorMessage: nil)
    }

    private static func largestFit(in range: ClosedRange<Int>, fits: (Int) -> Bool) -> Int {
        var low = range.lowerBound
        var high = range.upperBound
        while low < high {
            let mid = (low + high + 1) / 2
            if fits(mid) { low = mid } else { high = mid - 1 }
        }
        return low
    }

    private static func unicodeScalarBoundary(in string: String, utf8Offset: Int) -> String.Index {
        let utf8 = string.utf8
        let clamped = min(max(0, utf8Offset), utf8.count)
        var index = utf8.index(utf8.startIndex, offsetBy: clamped)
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
        self.approved = approved
        self.grantedScope = grantedScope
        self.message = message
    }
}

public struct RemoteChatSessionRequest: Codable, Sendable, Equatable {
    public let sessionID: UUID
    public let turnID: String?

    public init(sessionID: UUID, turnID: String? = nil) {
        self.sessionID = sessionID
        self.turnID = turnID
    }
}

/// Asks a Mac what one step of a chat ran, changed or found.
public struct RemoteStepWorkRequest: Codable, Sendable, Equatable {
    public let sessionID: UUID
    public let workID: UUID

    public init(sessionID: UUID, workID: UUID) {
        self.sessionID = sessionID
        self.workID = workID
    }
}

public struct RemoteChatChangeRequest: Codable, Sendable, Equatable {
    public let sessionID: UUID
    public let change: ChatChange

    public init(sessionID: UUID, change: ChatChange) {
        self.sessionID = sessionID
        self.change = change
    }
}

public struct RemoteFolderChangeRequest: Codable, Sendable, Equatable {
    public let path: String
    public let settings: ChatFolderSettings

    public init(path: String, settings: ChatFolderSettings) {
        self.path = path
        self.settings = settings
    }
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
        self.id = id
        self.filename = filename
        self.mimeType = mimeType
        self.data = data
    }

    public var hasValidContent: Bool {
        guard !data.isEmpty, data.count <= Self.maxBytes, Self.allowedMimeTypes.contains(mimeType) else { return false }
        return mimeType == "image/png" ? data.starts(with: Self.pngSignature) : data.starts(with: Self.jpegSignature)
    }

    public var sanitizedFilename: String {
        let base = (filename as NSString).lastPathComponent
            .replacingOccurrences(of: "/", with: "")
            .replacingOccurrences(of: "\\", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = mimeType == "image/jpeg" ? "Handwriting.jpg" : "Handwriting.png"
        guard !base.isEmpty, base != ".", base != ".." else { return fallback }
        let ext = (base as NSString).pathExtension.lowercased()
        let requiredExt = mimeType == "image/jpeg" ? ["jpg", "jpeg"] : ["png"]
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

public struct RemoteChatSendRequest: Codable, Sendable, Equatable {
    public let sessionID: UUID?
    public let prompt: String
    public let steer: Bool
    public let activeTabURL: String?
    public let activeTabTitle: String?
    public let workspacePath: String?
    public let clearWorkspace: Bool
    /// Optional client-assigned turn identifier echoed on live streaming frames.
    public let turnID: String?
    /// Optional provider, model, and reasoning effort chosen by the remote client for this turn.
    public let providerID: String?
    public let modelID: String?
    public let effortID: String?
    /// Fingerprints of the pages the person took out of the chat, which its agent doesn't read on the host either.
    /// Nil from a device that doesn't say.
    public let takenOutPages: [String]?
    /// The Space the chat belongs to, which the host refuses while it is locked or unknown there. Nil from a device
    /// that doesn't say.
    public let spaceID: UUID?
    /// What the prompt quotes from the chat, whose words the prompt carries too. Nil from a device that doesn't say.
    public let quotes: [ChatQuote]?
    /// Whether the sender can draw by hand (an iPad). Nil from older devices and non-iPad clients.
    public let supportsHandwriting: Bool?
    /// Optional inline image attachments sent with the prompt. Nil from older devices and text-only prompts.
    public let attachments: [RemoteChatAttachment]?

    public init(
        sessionID: UUID? = nil, prompt: String, steer: Bool = false, activeTabURL: String? = nil,
        activeTabTitle: String? = nil, workspacePath: String? = nil, clearWorkspace: Bool = false,
        turnID: String? = nil, providerID: String? = nil, modelID: String? = nil, effortID: String? = nil,
        takenOutPages: [String]? = nil, spaceID: UUID? = nil, quotes: [ChatQuote]? = nil,
        supportsHandwriting: Bool? = nil, attachments: [RemoteChatAttachment]? = nil
    ) {
        self.sessionID = sessionID
        self.prompt = prompt
        self.steer = steer
        self.activeTabURL = activeTabURL
        self.activeTabTitle = activeTabTitle
        self.workspacePath = workspacePath
        self.clearWorkspace = clearWorkspace
        self.turnID = turnID
        self.providerID = providerID
        self.modelID = modelID
        self.effortID = effortID
        self.takenOutPages = takenOutPages
        self.spaceID = spaceID
        self.quotes = quotes
        self.supportsHandwriting = supportsHandwriting
        self.attachments = attachments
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
        supportsHandwriting = try c.decodeIfPresent(Bool.self, forKey: .supportsHandwriting)
        attachments = try c.decodeIfPresent([RemoteChatAttachment].self, forKey: .attachments)
    }
}

public struct RemoteApprovalDecisionRequest: Codable, Sendable, Equatable {
    public let approvalID: UUID
    public let approved: Bool
    /// Whether a yes lasts, as the question's `alwaysTitle` offered.
    public let always: Bool
    public let chosenWorkspacePath: String?
    public let signedAt: Date

    public init(
        approvalID: UUID, approved: Bool, always: Bool = false, chosenWorkspacePath: String? = nil,
        signedAt: Date = Date()
    ) {
        self.approvalID = approvalID
        self.approved = approved
        self.always = always
        self.chosenWorkspacePath = chosenWorkspacePath
        self.signedAt = signedAt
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

/// Live streaming event frame with optional turn ownership and sequence metadata.
public struct RemoteAgentStreamFrame: Sendable, Equatable {
    public let sessionID: UUID
    public let turnID: String?
    public let sequence: Int?
    public let event: RemoteAgentStreamEvent

    public init(
        sessionID: UUID, turnID: String? = nil, sequence: Int? = nil, event: RemoteAgentStreamEvent
    ) {
        self.sessionID = sessionID
        self.turnID = turnID
        self.sequence = sequence
        self.event = event
    }
}

/// Filters live chat streaming frames so delayed or out-of-order frames from an earlier turn
/// never mutate or terminate the active turn after steering.
public struct AgentStreamTurnFilter: Sendable {
    public var activeTurnID: String?
    private var lastSequenceByTurn: [String: Int] = [:]

    public init(activeTurnID: String? = nil) {
        self.activeTurnID = activeTurnID
    }

    public mutating func accepts(_ frame: RemoteAgentStreamFrame) -> Bool {
        if let activeTurnID, let frameTurnID = frame.turnID, frameTurnID != activeTurnID {
            return false
        }
        if let frameTurnID = frame.turnID, let sequence = frame.sequence {
            if let last = lastSequenceByTurn[frameTurnID], sequence <= last {
                return false
            }
            lastSequenceByTurn[frameTurnID] = sequence
        }
        return true
    }

    public mutating func reset(to turnID: String?) {
        activeTurnID = turnID
        lastSequenceByTurn.removeAll(keepingCapacity: true)
    }
}

/// Live streaming agent event pushed over an encrypted `SecureChannel` during a remote turn.
public enum RemoteAgentStreamEvent: Codable, Sendable, Equatable {
    case textDelta(String)
    case reasoningDelta(String)
    case modelResolved(String)
    case toolCallStarted(id: String, toolName: String)
    case toolCallDetail(id: String, detail: String, kind: String? = nil, intent: String? = nil)
    case toolCallFinished(id: String, isError: Bool)
    /// What a call ran, changed or found, as far as its agent has said.
    case toolCallWork(id: String, AgentStepWork)
    /// What a running command printed since the last of these.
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
    private let session: LinkSession

    public init(session: LinkSession) { self.session = session }
    public func close() async { await session.close() }

    private func invokeOK(
        _ capability: String, _ method: String, payload: Data = Data(), timeout: Double = 10.0
    ) async throws -> Data {
        let reply = try await session.invoke(
            capability: capability, method: method, payload: payload, timeoutSeconds: timeout)
        guard reply.ok else {
            throw DeviceLinkError.handshakeFailed(reply.errorMessage ?? "\(capability).\(method) failed")
        }
        return reply.payload
    }

    func call<R: Decodable>(_ capability: String, _ method: String, timeout: Double = 10.0) async throws -> R {
        try DeviceLinkCodec.decode(R.self, from: try await invokeOK(capability, method, timeout: timeout))
    }

    func call<B: Encodable, R: Decodable>(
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

    /// Streams live `RemoteAgentStreamEvent` frames pushed from the host for `sessionID` (or all sessions if nil).
    public func subscribeAgentEvents(sessionID: UUID? = nil) async -> AsyncStream<
        (sessionID: UUID, event: RemoteAgentStreamEvent)
    > {
        await mapEvents(capability: RemoteAgentStreamEvent.capabilityID, sessionID: sessionID) {
            RemoteAgentStreamEvent.decodeFrame(from: $0).map { ($0.sessionID, $0.event) }
        }
    }

    public func listShareableTabs() async throws -> [ShareableTab] { try await call("tabs", "list") }
    public func sendTab(urlString: String, title: String?) async throws {
        try await send("tabs", "send", SendTabRequest(urlString: urlString, title: title))
    }
    public func runRemoteAsk(_ req: RemoteAskRequest) async throws -> RemoteAskResponse {
        try await call("agents", "run", req)
    }
    public func listChatSessions() async throws -> RemoteChatList { try await call("agents", "sessions") }
    public func fetchChatSession(_ sessionID: UUID) async throws -> RemoteChatSessionDetail {
        try await call("agents", "session", RemoteChatSessionRequest(sessionID: sessionID))
    }

    /// What step `workID` of chat `sessionID` ran, changed or found. A Mac that predates it refuses.
    public func fetchStepWork(_ workID: UUID, in sessionID: UUID) async throws -> AgentStepWork {
        try await call("agents", "work", RemoteStepWorkRequest(sessionID: sessionID, workID: workID))
    }

    /// The piece of a file that `request` asks for. A Mac that predates it refuses.
    public func fetchFile(_ request: ChatFileRequest) async throws -> ChatFilePiece {
        try await call("agents", "file", request, timeout: 30.0)
    }

    public func sendChatMessage(_ req: RemoteChatSendRequest) async throws -> RemoteChatSessionDetail {
        try await call("agents", "send", req)
    }

    /// Has the host do to a chat what the person did to it here.
    public func changeChat(_ sessionID: UUID, _ change: ChatChange) async throws {
        try await send("agents", "change", RemoteChatChangeRequest(sessionID: sessionID, change: change))
    }

    /// Has the host keep `settings` for its folder `path`.
    public func changeFolder(_ path: String, _ settings: ChatFolderSettings) async throws {
        try await send("agents", "changeFolder", RemoteFolderChangeRequest(path: path, settings: settings))
    }

    /// Does what `request` asks in the host's folders. A Mac that predates it refuses. The first look in some folders
    /// waits for the person there to let Ohm in.
    public func browseFolders(_ request: FolderBrowseRequest) async throws -> FolderListing {
        try await call("agents", "browseFolders", request, timeout: 20.0)
    }

    /// Exchanges reachable routes with the host: advertises `routes` when non-empty, and returns any
    /// own-network routes (`bonjourLAN`, `tailscaleTCP`) the host advertises back so iPhone and iPad
    /// automatically learn Tailscale routes even after pairing over Bonjour.
    @discardableResult
    public func tellRoutes(_ routes: [LinkRoute] = []) async throws -> [LinkRoute] {
        let reply = try await session.invoke(
            capability: "agents", method: "routes", payload: try DeviceLinkCodec.encode(routes))
        guard !reply.payload.isEmpty,
            let peerRoutes = try? DeviceLinkCodec.decode([LinkRoute].self, from: reply.payload)
        else { return [] }
        return Array(peerRoutes.filter(\.staysInOwnNetworks).prefix(8))
    }

    /// Has the host move a chat of its own to another Mac, which takes as long as the chat's folder does.
    public func moveChat(_ request: ChatMoveRequest) async throws -> ChatMoveAnswer {
        try await call("agents", "moveChat", request, timeout: 3_600)
    }

    /// Has the host take a chat whose files were sent before.
    public func takeChat(_ arrival: ChatMoveArrival) async throws -> ChatMoveAnswer {
        try await call("agents", "takeChat", arrival, timeout: 3_600)
    }

    public func sendPiece(_ piece: ChatMovePiece) async throws {
        try await send("agents", "movePiece", piece, timeout: 60)
    }

    /// Tells the host which of its chats the person reads here, or that they read none.
    public func viewChat(_ sessionID: UUID?) async throws {
        _ = try await session.invoke(
            capability: "agents", method: "view", payload: try DeviceLinkCodec.encode(sessionID))
    }

    /// Revokes the agent's lease on `sessionID` on the host Mac (manual Take Over).
    public func revokeLease(sessionID: UUID) async throws -> Bool {
        try await callBool("revokeLease", sessionID: sessionID)
    }

    /// Restores the agent's lease on `sessionID` on the host Mac (Hand Back).
    public func restoreLease(sessionID: UUID) async throws -> Bool {
        try await callBool("restoreLease", sessionID: sessionID)
    }

    /// Yields when the host's list of chats changed. Changes nobody has read yet count as one.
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

    /// Asks the host to name a chat, waiting as long as the host's agent may take. Nil when it wrote no title.
    public func writeChatTitle(_ request: ChatTitleRequest) async throws -> String? {
        try await call("agents", "title", request, timeout: 40.0)
    }

    public func updateProviderSettings(_ patch: RemoteProviderSettingsPatch) async throws
        -> RemoteProviderSettingsSnapshot
    {
        // A change to permissions may wait for the Mac's owner to allow it there.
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

    // MARK: - Peer Browser-State Sync

    public var isSessionOpen: Bool { get async { await session.isOpen } }
    public var isPeerRevoked: Bool { get async { await session.isPeerRevoked } }

    public func channelAuthState() async -> (authenticated: Bool, pinned: Bool) {
        let isOpen = await session.isOpen
        let isRevoked = await session.isPeerRevoked
        let peer = session.channel.peer
        let authenticated = isOpen && !isRevoked && !peer.fingerprint.isEmpty
        return (authenticated, authenticated && !peer.publicKeyData.isEmpty)
    }

    public func fetchSyncManifest(
        cursor: Int = 0, limit: Int = PeerSyncEngine.defaultManifestPageSize, known: UUID? = nil,
        takes: Set<String>? = nil
    ) async throws -> PeerSyncManifestResponse {
        let data = try DeviceLinkCodec.encode(
            PeerSyncManifestRequest(cursor: cursor, limit: limit, known: known, takes: takes))
        let reply = try await session.invoke(
            capability: "sync", method: "manifest", payload: data, timeoutSeconds: 15.0)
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

    /// Tells the device that sync is off here now. An earlier Ohm doesn't know the word.
    public func stopSync() async throws {
        _ = try await session.invoke(capability: "sync", method: "stop", payload: Data(), timeoutSeconds: 5.0)
    }

    public func subscribeSyncChanged() async -> AsyncStream<Void> {
        await mapEvents(capability: "sync") { $0.kind == "sync.changed" ? () : nil }
    }
}
