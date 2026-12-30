import CryptoKit
import Foundation
import OhmAgentRuntime
import OhmCore
import OhmDeviceLink
import OhmDeviceLinkHost
import Testing

@Suite("Agent Relay remote chat sessions")
struct RemoteChatRelayTests {
    /// Encrypted host/client session pair over an in-memory pipe, with `capability` registered on the host.
    private func connect(
        scope: DeviceLinkScope,
        _ capability: AgentRelayCapability,
        maxFrameBytes: Int? = nil
    ) async throws -> (host: LinkSession, clientSession: LinkSession, serverPipe: any LinkPipe) {
        let (cPipe, rawServer) = await InMemoryLinkPipe.makePair()
        let sPipe: any LinkPipe =
            maxFrameBytes.map { FaultInjectingLinkPipe(wrapping: rawServer, maxFrameBytes: $0) } ?? rawServer
        async let sChTask = SecureChannel.establish(
            over: sPipe, localIdentity: DeviceIdentity(name: "Mac mini", kind: .macDesktop), isInitiator: false)
        async let cChTask = SecureChannel.establish(
            over: cPipe, localIdentity: DeviceIdentity(name: "iPhone", kind: .iPhone), isInitiator: true)
        let (sCh, cCh) = try await (sChTask, cChTask)
        let host = LinkSession(channel: sCh, grantedScope: scope)
        let clientSession = LinkSession(channel: cCh, grantedScope: scope)
        await host.register(capability)
        await host.start()
        await clientSession.start()
        return (host, clientSession, sPipe)
    }

    private func linked(_ identity: DeviceIdentity, scope: DeviceLinkScope, id: UUID? = nil) -> LinkedDevice {
        LinkedDevice(
            id: id ?? identity.deviceID, name: identity.name, kind: identity.kind,
            publicKeyFingerprint: identity.fingerprint, publicKeyData: identity.publicKeyData,
            grantedScope: scope, routes: [])
    }

    private func makeHostServer(
        hostIdentity: DeviceIdentity = DeviceIdentity(name: "Mac mini", kind: .macDesktop),
        listener: InMemoryListenerTransport = InMemoryListenerTransport(),
        lookupPeer: @escaping @Sendable (String) async -> LinkedDevice?,
        relay: AgentRelayCapability? = nil
    ) async -> (server: DeviceLinkHostServer, hostIdentity: DeviceIdentity, listener: InMemoryListenerTransport) {
        let server = DeviceLinkHostServer(
            identity: hostIdentity, transport: listener, lookupPeer: lookupPeer, onPeerPaired: { _ in })
        if let relay { await server.register(relay) }
        await server.startHosting()
        return (server, hostIdentity, listener)
    }

    private func connectPeer(
        _ peer: DeviceIdentity, to hostIdentity: DeviceIdentity, via listener: InMemoryListenerTransport,
        scope: DeviceLinkScope, maxFrameBytes: Int? = nil
    ) async throws -> LinkSession {
        let (cPipe, rawServer) = await InMemoryLinkPipe.makePair()
        let sPipe: any LinkPipe =
            maxFrameBytes.map { FaultInjectingLinkPipe(wrapping: rawServer, maxFrameBytes: $0) } ?? rawServer
        listener.yield(sPipe)
        let channel = try await SecureChannel.establish(
            over: cPipe, localIdentity: peer, isInitiator: true,
            expectedPeerFingerprint: hostIdentity.fingerprint)
        let session = LinkSession(channel: channel, grantedScope: scope)
        await session.start()
        return session
    }

    private func waitUntil(iterations: Int = 50, interval: Duration = .milliseconds(10), _ cond: () async -> Bool) async
    {
        for _ in 0..<iterations {
            if await cond() { return }
            try? await Task.sleep(for: interval)
        }
    }

    @Test("Presence and notification receipts travel on the authenticated chat reader session")
    func notificationRouting() async throws {
        let report = DevicePresenceReport(
            awake: true, unlocked: true, foreground: true, idleAge: 0, viewedSessions: [UUID(), UUID()], sequence: 2)
        let seen = LockedBox<DevicePresenceReport?>(nil)
        let receipt = LockedBox<AgentNotificationReceipt?>(nil)
        let relay = AgentRelayCapability(
            onListChatSessions: {
                var list = RemoteChatList([])
                list.notificationRoutingVersion = 1
                return list
            },
            onPresence: { value, _ in seen.mutate { $0 = value } },
            onReceipt: { value, _ in receipt.mutate { $0 = value } },
            onRunRemoteAsk: { _, _ in RemoteAskResponse(accepted: false, threadLabel: "", summary: "") })
        let (host, session, _) = try await connect(scope: .tabsOnly, relay)
        let client = DeviceLinkClient(session: session)
        #expect(try await client.listChatSessions().notificationRoutingVersion == 1)
        try await client.reportPresence(report)
        #expect(seen.value == report)
        let events = await session.subscribeEvents(capability: AgentNotificationEvent.capability)
        var iterator = events.makeAsyncIterator()
        for kind in [AgentNotificationEvent.notify, .dismiss] {
            let event = LinkStreamEvent(
                capability: AgentNotificationEvent.capability, sessionID: UUID(), kind: kind.rawValue)
            try await host.emit(event: event, requiredScope: AgentNotificationEvent.scope)
            let received = await iterator.next()
            #expect(received?.eventID == event.eventID)
            let ack = AgentNotificationReceipt(eventID: event.eventID, accepted: true)
            try await client.acknowledge(ack)
            #expect(receipt.value == ack)
        }
        await session.close()
        await host.close()
    }

    @Test("A folder's settings go to its Mac with the right to run agents, and a list from an older Mac has none")
    func folders() async throws {
        let kept = LockedBox<[String: ChatFolderSettings]>([:])
        var named = ChatFolderSettings()
        named.name = "Trip"
        let settings = named
        func relay() -> AgentRelayCapability {
            AgentRelayCapability(
                onListChatSessions: {
                    var list = RemoteChatList([])
                    list.folders = [ChatFolder(path: "/work/trip", settings: settings)]
                    return list
                },
                onChangeFolder: { path, settings in
                    kept.mutate { $0[path] = settings }
                    return path == "/work/trip"
                },
                onRunRemoteAsk: { _, _ in RemoteAskResponse(accepted: true, threadLabel: "Mac", summary: "ok") })
        }
        let (host, session, _) = try await connect(scope: .approve, relay())
        let client = DeviceLinkClient(session: session)
        #expect(try await client.listChatSessions().folders?.first?.settings.name == "Trip")
        try await client.changeFolder("/work/trip", settings)
        #expect(kept.value == ["/work/trip": settings])
        await #expect(throws: (any Error).self) { try await client.changeFolder("/etc", settings) }
        await session.close()
        await host.close()

        let (reader, readerSession, _) = try await connect(scope: .tabsOnly, relay())
        await #expect(throws: (any Error).self) {
            try await DeviceLinkClient(session: readerSession).changeFolder("/work/trip", settings)
        }
        await readerSession.close()
        await reader.close()
        let older = Data(#"{"chats":[],"isComplete":true,"spaceIDs":[]}"#.utf8)
        let decodedOlder = try JSONDecoder().decode(RemoteChatList.self, from: older)
        #expect(decodedOlder.folders == nil)
        #expect(decodedOlder.hostLoad == nil)
        #expect(decodedOlder.notificationRoutingVersion == nil)

        var listA = RemoteChatList([], isComplete: true)
        listA.hostLoad = DeviceHostLoad(
            loadRatio: 0.2, memoryPressure: .normal, activeTurns: 1, maxConcurrentTurns: 4,
            sampledAt: Date(timeIntervalSince1970: 10))
        var listB = RemoteChatList([], isComplete: true)
        listB.hostLoad = DeviceHostLoad(
            loadRatio: 0.6, memoryPressure: .normal, activeTurns: 1, maxConcurrentTurns: 4,
            sampledAt: Date(timeIntervalSince1970: 20))
        #expect(listA.normalizedForChangeBroadcast() == listB.normalizedForChangeBroadcast())
    }

    @Test("A device looks through a Mac's folders with the right to run agents, and hears no from it as a refusal")
    func browsing() async throws {
        let asked = LockedBox<[FolderBrowseRequest]>([])
        let trip = FolderListing(path: "/work", folders: [.init(path: "/work/trip")], isChoosable: false)
        func relay() -> AgentRelayCapability {
            AgentRelayCapability(
                onBrowseFolders: { request in
                    asked.mutate { $0.append(request) }
                    return request == .open(path: nil) ? trip : nil
                },
                onRunRemoteAsk: { _, _ in RemoteAskResponse(accepted: true, threadLabel: "Mac", summary: "ok") })
        }
        let (host, session, _) = try await connect(scope: .approve, relay())
        let client = DeviceLinkClient(session: session)
        #expect(try await client.browseFolders(.open(path: nil)) == trip)
        await #expect(throws: DeviceLinkError.self) { try await client.browseFolders(.choose(path: "/etc")) }
        #expect(asked.value == [.open(path: nil), .choose(path: "/etc")])
        await session.close()
        await host.close()

        let (reader, readerSession, _) = try await connect(scope: .tabsOnly, relay())
        await #expect(throws: (any Error).self) {
            try await DeviceLinkClient(session: readerSession).browseFolders(.open(path: nil))
        }
        #expect(asked.value.count == 2)
        await readerSession.close()
        await reader.close()
    }

    @Test("A Mac says where it can be reached, and only within the person's own networks")
    func routes() async throws {
        let heard = LockedBox<[LinkRoute]>([])
        let relay = AgentRelayCapability(
            onHearRoutes: { routes, _ in heard.mutate { $0 = routes } },
            onProvideRoutes: {
                [
                    LinkRoute(kind: .bonjourLAN, endpoint: "Mini"),
                    LinkRoute(kind: .tailscaleTCP, endpoint: "mini.tail.ts.net", port: 48_921),
                    LinkRoute(kind: .tailscaleTCP, endpoint: "100.104.44.70", port: 48_921),
                    LinkRoute(kind: .tailscaleTCP, endpoint: "8.8.8.8", port: 48_921),
                ]
            },
            onRunRemoteAsk: { _, _ in RemoteAskResponse(accepted: true, threadLabel: "Mac", summary: "ok") })
        let (host, session, _) = try await connect(scope: .tabsOnly, relay)
        let own = [
            LinkRoute(kind: .bonjourLAN, endpoint: "Book"), LinkRoute(kind: .tailscaleTCP, endpoint: "a.b.ts.net"),
            LinkRoute(kind: .tailscaleTCP, endpoint: "100.96.1.2", port: 48_921),
        ]
        let others = [
            LinkRoute(kind: .tailscaleTCP, endpoint: "8.8.8.8"), LinkRoute(kind: .tailscaleTCP, endpoint: "100.1.2.3"),
            LinkRoute(kind: .tailscaleTCP, endpoint: "ts.net.example.com"),
            LinkRoute(kind: .directURL, endpoint: "wss://example.com"),
        ]
        let returned = try await DeviceLinkClient(session: session).tellRoutes(others + own)
        #expect(heard.value == own)
        #expect(
            returned == [
                LinkRoute(kind: .bonjourLAN, endpoint: "Mini"),
                LinkRoute(kind: .tailscaleTCP, endpoint: "mini.tail.ts.net", port: 48_921),
                LinkRoute(kind: .tailscaleTCP, endpoint: "100.104.44.70", port: 48_921),
            ])
        // An iPhone/iPad sending empty routes learns the Mac's routes without clearing the host's record.
        let mobileLearned = try await DeviceLinkClient(session: session).tellRoutes([])
        #expect(mobileLearned.count == 3)
        #expect(heard.value == own)
        await session.close()
        await host.close()
    }

    @Test("A chat moves with the right to run agents, to the device that asks when it names no other")
    func moving() async throws {
        let pieces = LockedBox<[ChatMovePiece]>([])
        let asked = LockedBox<[(ChatMoveRequest, UUID)]>([])
        let answer = ChatMoveAnswer.moved(sessionID: UUID(), leftBehind: [".env"])
        func relay() -> AgentRelayCapability {
            AgentRelayCapability(
                onMoveChat: { request, peer in
                    asked.mutate { $0.append((request, peer.peerID)) }
                    return answer
                },
                onTakePiece: { piece in
                    pieces.mutate { $0.append(piece) }
                    return piece.name != "../up"
                },
                onTakeChat: { $0.folder?.checkout?.isPartial == true ? .needsWholeHistory : .refused("No") },
                onRunRemoteAsk: { _, _ in RemoteAskResponse(accepted: true, threadLabel: "Mac", summary: "ok") })
        }
        let (host, session, _) = try await connect(scope: .approve, relay())
        let client = DeviceLinkClient(session: session)
        let request = ChatMoveRequest(sessionID: UUID(), destination: nil, bringsFolder: true)
        #expect(try await client.moveChat(request) == answer)
        #expect(asked.value.map(\.0) == [request])
        // As large as any that is sent.
        let piece = ChatMovePiece(moveID: UUID(), name: "a", offset: 7, data: Data(repeating: 7, count: 512 * 1024))
        try await client.sendPiece(piece)
        #expect(pieces.value == [piece])
        let bad = ChatMovePiece(moveID: UUID(), name: "../up", offset: 0, data: Data())
        await #expect(throws: DeviceLinkError.self) { try await client.sendPiece(bad) }
        let folder = MovedFolder(
            place: "Code/trip", subfolder: "", snapshot: "b",
            checkout: .init(branch: "main", tip: "a", staged: nil, remote: "r", isPartial: true), leftBehind: [])
        #expect(try await client.takeChat(.init(moveID: UUID(), folder: folder)) == .needsWholeHistory)
        #expect(try await client.takeChat(.init(moveID: UUID(), folder: nil)) == .refused("No"))
        await session.close()
        await host.close()

        let (reader, readerSession, _) = try await connect(scope: .tabsOnly, relay())
        let onlooker = DeviceLinkClient(session: readerSession)
        await #expect(throws: (any Error).self) { try await onlooker.moveChat(request) }
        await #expect(throws: (any Error).self) { try await onlooker.sendPiece(piece) }
        await #expect(throws: (any Error).self) { try await onlooker.takeChat(.init(moveID: UUID(), folder: nil)) }
        #expect(asked.value.count == 1 && pieces.value.count == 2)
        await readerSession.close()
        await reader.close()
    }

    @Test("list, read, send, steer and stop round-trip through DeviceLinkClient")
    func chatRoundTrip() async throws {
        let sessionID = UUID()
        let summary = RemoteChatSessionSummary(
            id: sessionID, title: "Stripe payouts", spaceName: "Work", preview: "Looking…", isRunning: true,
            messageCount: 2)
        let sent = LockedBox<[RemoteChatSendRequest]>([])
        let stopped = LockedBox<[UUID]>([])
        let relay = AgentRelayCapability(
            onListChatSessions: { RemoteChatList([summary]) },
            onFetchChatSession: { id in
                id == sessionID
                    ? RemoteChatSessionDetail(session: summary, messages: [RemoteChatMessage(role: "user", text: "hi")])
                    : nil
            },
            onSendChatMessage: { req, peer in
                sent.mutate { $0.append(req) }
                return RemoteChatSessionDetail(
                    session: summary,
                    messages: [
                        RemoteChatMessage(role: "user", text: "\(peer.peerName): \(req.prompt)"),
                        RemoteChatMessage(role: "assistant", text: "", isStreaming: true),
                    ])
            },
            onStopChatSession: { id, _, _ in
                stopped.mutate { $0.append(id) }
                return id == sessionID
            },
            onRunRemoteAsk: { _, _ in RemoteAskResponse(accepted: true, threadLabel: "Mac", summary: "ok") }
        )
        let (host, clientSession, _) = try await connect(scope: .approve, relay)
        let client = DeviceLinkClient(session: clientSession)

        #expect(try await client.listChatSessions().chats == [summary])
        let detail = try await client.fetchChatSession(sessionID)
        #expect(detail.session == summary && detail.messages.map(\.text) == ["hi"])
        await #expect(throws: (any Error).self) { try await client.fetchChatSession(UUID()) }

        let req = RemoteChatSendRequest(
            sessionID: sessionID, prompt: "Summarize", steer: true, activeTabURL: "https://stripe.com",
            activeTabTitle: "Stripe", clearWorkspace: true,
            providerID: "claude", modelID: "claude-opus-4-6", effortID: "high",
            takenOutPages: ["ab12"],
            trustDial: .look, delegatedDepth: 1, isOffloaded: true, compactLimit: 400_000,
            handoffContext: "### Earlier in this conversation\n\nUser: hi\nAssistant: hello",
            isEphemeralOffload: true)
        let reply = try await client.sendChatMessage(req)
        #expect(reply.messages.first?.text == "iPhone: Summarize")
        #expect(reply.messages.last?.isStreaming == true)
        #expect(sent.value == [req])
        #expect(sent.value.first?.clearWorkspace == true)
        #expect(sent.value.first?.providerID == "claude")
        #expect(sent.value.first?.modelID == "claude-opus-4-6")
        #expect(sent.value.first?.effortID == "high")
        #expect(sent.value.first?.trustDial == .look)
        #expect(sent.value.first?.delegatedDepth == 1)
        #expect(sent.value.first?.isOffloaded == true)
        #expect(sent.value.first?.compactLimit == 400_000)
        #expect(
            sent.value.first?.handoffContext
                == "### Earlier in this conversation\n\nUser: hi\nAssistant: hello")
        #expect(sent.value.first?.isEphemeralOffload == true)

        // Legacy payload without provider/model/effort, offload ceiling, or handoff fields still decodes cleanly.
        let legacySend = #"{"prompt":"Legacy","steer":false}"#
        let decodedLegacy = try JSONDecoder().decode(RemoteChatSendRequest.self, from: Data(legacySend.utf8))
        #expect(decodedLegacy.prompt == "Legacy")
        #expect(decodedLegacy.providerID == nil && decodedLegacy.modelID == nil && decodedLegacy.effortID == nil)
        #expect(
            decodedLegacy.trustDial == nil && decodedLegacy.delegatedDepth == nil && decodedLegacy.isOffloaded == nil)
        #expect(decodedLegacy.handoffContext == nil && decodedLegacy.isEphemeralOffload == nil)

        #expect(try await client.stopChatSession(sessionID))
        await #expect(throws: (any Error).self) { try await client.stopChatSession(UUID()) }
        #expect(stopped.value.first == sessionID)

        await clientSession.close()
        await host.close()
    }

    @Test("A reply carries its outcome and memory receipts, and an older host's reply still decodes")
    func replyOutcomeRoundTrip() async throws {
        let sessionID = UUID()
        let summary = RemoteChatSessionSummary(id: sessionID, title: "t", spaceName: "", preview: "")
        let failed = RemoteChatMessage(role: "assistant", text: "", errorMessage: "No agents installed")
        let receipt = RemoteChatMemoryReceipt(
            id: "aside-site-www-overleaf-com", title: "Overleaf",
            filePath: "sites/www.overleaf.com/aside-site-www-overleaf-com.md", scopeLabel: "Site www.overleaf.com",
            matchReason: "This site", score: 3, excerpt: "Compile with latexmk.", tokenCost: 6)
        let stopped = RemoteChatMessage(role: "assistant", text: "Half", wasStopped: true, memoryReceipts: [receipt])
        let relay = AgentRelayCapability(
            onListChatSessions: { RemoteChatList([]) },
            onFetchChatSession: { _ in RemoteChatSessionDetail(session: summary, messages: [failed, stopped]) },
            onRunRemoteAsk: { _, _ in RemoteAskResponse(accepted: false, threadLabel: "", summary: "") }
        )
        let (host, clientSession, _) = try await connect(scope: .tabsOnly, relay)
        let detail = try await DeviceLinkClient(session: clientSession).fetchChatSession(sessionID)
        #expect(detail.messages == [failed, stopped])
        #expect(detail.messages.first?.errorMessage == "No agents installed")
        #expect(detail.messages.last?.wasStopped == true)
        #expect(detail.messages.first?.memoryReceipts == nil)
        #expect(detail.messages.last?.memoryReceipts == [receipt])
        await clientSession.close()
        await host.close()

        let legacy = #"{"id":"\#(UUID().uuidString)","role":"assistant","text":"Hi","timestamp":0,"isStreaming":false}"#
        let message = try JSONDecoder().decode(RemoteChatMessage.self, from: Data(legacy.utf8))
        #expect(message.text == "Hi" && message.errorMessage == nil && message.wasStopped == nil)
        #expect(message.memoryReceipts == nil)
    }

    @Test("A delegated chat keeps its ID and where it came from, and a peer that knows of neither still decodes")
    func delegationRoundTrip() throws {
        let origin = RemoteChatOrigin(deviceID: UUID(), threadID: UUID(), title: "Plan the trip")
        let delegation = RemoteChatDelegation(
            from: origin, taskID: UUID(), title: "Fares", role: "Reviewer", usesWorktree: true)
        let childID = UUID()
        let request = RemoteChatSendRequest(
            sessionID: childID, prompt: "Compare", workspacePath: "/work/trip", delegatedDepth: 1,
            delegation: delegation)
        let sent = try DeviceLinkCodec.decode(
            RemoteChatSendRequest.self, from: DeviceLinkCodec.encode(request))
        #expect(sent == request)
        #expect(sent.sessionID == childID)
        #expect(sent.delegation?.parentThreadID == origin.threadID)

        var summary = RemoteChatSessionSummary(id: childID, title: "Fares", spaceName: "", preview: "")
        summary.parentThreadID = origin.threadID
        summary.delegatedFrom = origin
        summary.delegatedTaskID = delegation.delegatedTaskID
        summary.rewoundTurnIDs = [UUID()]
        var list = RemoteChatList([summary])
        list.delegationVersion = RemoteChatDelegation.version
        #expect(try DeviceLinkCodec.decode(RemoteChatList.self, from: DeviceLinkCodec.encode(list)) == list)

        let older = try DeviceLinkCodec.decode(RemoteChatSendRequest.self, from: Data(#"{"prompt":"Hi"}"#.utf8))
        #expect(older.delegation == nil)
        #expect(older.forkedFromSessionID == nil)
        let olderList = try DeviceLinkCodec.decode(
            RemoteChatList.self, from: Data(#"{"chats":[],"isComplete":true,"spaceIDs":[]}"#.utf8))
        #expect(olderList.delegationVersion == nil)
        let olderSummary = try DeviceLinkCodec.decode(
            RemoteChatSessionSummary.self,
            from: DeviceLinkCodec.encode(RemoteChatSessionSummary(id: childID, title: "", spaceName: "", preview: "")))
        #expect(olderSummary.rewoundTurnIDs == nil)
        #expect(olderSummary.delegatedTrustCeiling == nil && olderSummary.delegatedDepth == nil)
    }

    @Test("Tabs Only can list and read chats but cannot send, stop, or run; Approve can send and stop")
    func scopeGating() async throws {
        let calls = LockedBox(0)
        let relay = AgentRelayCapability(
            onListChatSessions: { RemoteChatList([]) },
            onFetchChatSession: { id in
                RemoteChatSessionDetail(
                    session: RemoteChatSessionSummary(id: id, title: "t", spaceName: "Work", preview: ""), messages: [])
            },
            onSendChatMessage: { _, _ in
                calls.mutate { $0 += 1 }
                return RemoteChatSessionDetail(
                    session: RemoteChatSessionSummary(id: UUID(), title: "t", spaceName: "Work", preview: ""),
                    messages: [])
            },
            onStopChatSession: { _, _, _ in
                calls.mutate { $0 += 1 }
                return true
            },
            onRunRemoteAsk: { _, _ in RemoteAskResponse(accepted: true, threadLabel: "Mac", summary: "ok") }
        )
        let (host, clientSession, _) = try await connect(scope: .tabsOnly, relay)
        let client = DeviceLinkClient(session: clientSession)

        #expect(try await client.listChatSessions().chats.isEmpty)
        _ = try await client.fetchChatSession(UUID())
        await #expect(throws: (any Error).self) {
            try await client.sendChatMessage(RemoteChatSendRequest(prompt: "hi"))
        }
        await #expect(throws: (any Error).self) { try await client.stopChatSession(UUID()) }
        #expect(calls.value == 0)

        // Approve (the iPhone/iPad pairing default) on an Ask-mode host can chat and stop, but not one-shot run.
        await host.updateScope(.approve)
        _ = try await client.sendChatMessage(RemoteChatSendRequest(prompt: "hi"))
        #expect(try await client.stopChatSession(UUID()))
        #expect(calls.value == 2)
        await #expect(throws: (any Error).self) { try await client.runRemoteAsk(RemoteAskRequest(prompt: "go")) }

        await clientSession.close()
        await host.close()
    }

    @Test("agents.requestAccess requires host approval before upgrading a Tabs Only peer to Approve")
    func requestAskAccessRequiresHostApproval() async throws {
        let shouldApprove = LockedBox(false)
        let hostRef = LockedBox<LinkSession?>(nil)
        let relay = AgentRelayCapability(
            onSendChatMessage: { req, _ in
                RemoteChatSessionDetail(
                    session: RemoteChatSessionSummary(
                        id: req.sessionID ?? UUID(), title: "t", spaceName: "Work", preview: ""),
                    messages: [])
            },
            onRequestAskAccess: { peer in
                guard shouldApprove.value else {
                    return RemoteAccessUpgradeResponse(
                        approved: false, grantedScope: peer.effectiveScope, message: "Declined")
                }
                if let session = hostRef.value {
                    await session.updateScope(.approve)
                }
                return RemoteAccessUpgradeResponse(approved: true, grantedScope: .approve)
            },
            onRunRemoteAsk: { _, _ in RemoteAskResponse(accepted: true, threadLabel: "Mac", summary: "ok") }
        )
        let (host, clientSession, _) = try await connect(scope: .tabsOnly, relay)
        hostRef.mutate { $0 = host }
        let client = DeviceLinkClient(session: clientSession)

        // Declined request keeps peer at Tabs Only and sendChatMessage remains blocked.
        let declined = try await client.requestAskAccess(timeoutSeconds: 5)
        #expect(!declined.approved && declined.grantedScope == .tabsOnly && declined.message == "Declined")
        await #expect(throws: (any Error).self) {
            try await client.sendChatMessage(RemoteChatSendRequest(prompt: "blocked"))
        }

        // Approved request upgrades live scope so sendChatMessage immediately succeeds.
        shouldApprove.mutate { $0 = true }
        let approved = try await client.requestAskAccess(timeoutSeconds: 5)
        #expect(approved.approved && approved.grantedScope == .approve)
        _ = try await client.sendChatMessage(RemoteChatSendRequest(prompt: "allowed now"))

        // ActivePairingCeremony defaults grantedScope to .approve and honors explicit .tabsOnly.
        let identity = DeviceIdentity(name: "Host Mac", kind: .macDesktop)
        let defaultCeremony = ActivePairingCeremony(identity: identity, routes: [])
        #expect(defaultCeremony.grantedScope == .approve)
        let tabsCeremony = ActivePairingCeremony(identity: identity, routes: [], grantedScope: .tabsOnly)
        #expect(tabsCeremony.grantedScope == .tabsOnly)

        await clientSession.close()
        await host.close()
    }
    func privateSpaceChatCanary() async throws {
        let workID = UUID()
        let privateID = UUID()
        let lockedID = UUID()
        let canary = "PRIVATE_CHAT_CANARY_424242"
        let lockedCanary = "LOCKED_CHAT_CANARY_919191"

        let workSummary = RemoteChatSessionSummary(
            id: workID,
            title: "Release notes",
            spaceName: "Work",
            preview: "Here are the notes",
            modelLabel: "Claude Code · Sonnet",
            workspaceName: "wBlock",
            workspacePath: "/Users/test/projects/wBlock",
            updatedAt: Date(timeIntervalSince1970: 100),
            isRunning: true,
            messageCount: 2
        )
        let workDetail = RemoteChatSessionDetail(
            session: workSummary,
            messages: [
                RemoteChatMessage(role: "user", text: "Draft  the\nnotes"),
                RemoteChatMessage(
                    role: "assistant",
                    text: "Here are the notes",
                    isStreaming: true,
                    routeLabel: "Claude Code · Sonnet"
                ),
            ]
        )
        let hostSessions: [(isShareable: Bool, detail: RemoteChatSessionDetail)] = [
            (
                isShareable: false,
                detail: RemoteChatSessionDetail(
                    session: RemoteChatSessionSummary(
                        id: privateID,
                        title: canary,
                        spaceName: "Private",
                        preview: canary,
                        workspaceName: canary,
                        workspacePath: "/tmp/\(canary)"
                    ),
                    messages: [RemoteChatMessage(role: "user", text: canary)]
                )
            ),
            (
                isShareable: false,
                detail: RemoteChatSessionDetail(
                    session: RemoteChatSessionSummary(
                        id: lockedID,
                        title: lockedCanary,
                        spaceName: "Locked",
                        preview: lockedCanary
                    ),
                    messages: [RemoteChatMessage(role: "user", text: lockedCanary)]
                )
            ),
            (isShareable: true, detail: workDetail),
        ]

        let relay = AgentRelayCapability(
            onListChatSessions: {
                RemoteChatList(hostSessions.filter(\.isShareable).map(\.detail.session))
            },
            onFetchChatSession: { id in
                hostSessions.first { $0.isShareable && $0.detail.session.id == id }?.detail
            },
            onFetchStepWork: { request in
                request.sessionID == workID ? AgentStepWork(command: "ls", output: "a\nb", exitCode: 0) : nil
            },
            onRunRemoteAsk: { _, _ in RemoteAskResponse(accepted: false, threadLabel: "Mac", summary: "") }
        )
        let (host, clientSession, serverPipe) = try await connect(scope: .tabsOnly, relay)
        let client = DeviceLinkClient(session: clientSession)

        let sessions = try await client.listChatSessions().chats
        #expect(sessions.map(\.id) == [workID])
        let summary = try #require(sessions.first)
        #expect(summary.isRunning && summary.messageCount == 2 && summary.spaceName == "Work")
        #expect(summary.preview == "Here are the notes")
        #expect(summary.modelLabel?.contains("Sonnet") == true)
        #expect(summary.workspaceName == "wBlock")
        #expect(summary.workspacePath == "/Users/test/projects/wBlock")

        let detail = try await client.fetchChatSession(workID)
        #expect(detail.messages.map(\.role) == ["user", "assistant"])
        #expect(detail.messages.last?.isStreaming == true)
        await #expect(throws: (any Error).self) { try await client.fetchChatSession(privateID) }
        await #expect(throws: (any Error).self) { try await client.fetchChatSession(lockedID) }
        // What a step ran is part of reading its chat, and only of a chat the device may read.
        #expect(try await client.fetchStepWork(UUID(), in: workID).output == "a\nb")
        await #expect(throws: (any Error).self) { try await client.fetchStepWork(UUID(), in: lockedID) }

        let canaryBytes = Data(canary.utf8)
        let lockedCanaryBytes = Data(lockedCanary.utf8)
        let pipe = try #require(serverPipe as? InMemoryLinkPipe)
        for frame in await pipe.recordedOutgoingCiphertext {
            #expect(frame.range(of: canaryBytes) == nil)
            #expect(frame.range(of: lockedCanaryBytes) == nil)
        }
        await clientSession.close()
        await host.close()
    }

    @Test(
        "Live streaming frames deliver token deltas, tool updates, and approvals over SecureChannel and stop on revoke")
    func liveStreamingEventsOverSecureChannel() async throws {
        let relay = AgentRelayCapability(
            onRunRemoteAsk: { _, _ in RemoteAskResponse(accepted: true, threadLabel: "Mac", summary: "") }
        )
        let (host, clientSession, _) = try await connect(scope: .approve, relay)
        let client = DeviceLinkClient(session: clientSession)
        let sessionID = UUID()
        let stream = await client.subscribeAgentFrames(sessionID: sessionID)

        let collector = Task<[RemoteAgentStreamEvent], Never> {
            var received: [RemoteAgentStreamEvent] = []
            for await frame in stream {
                received.append(frame.event)
                if case .completed = frame.event { break }
            }
            return received
        }

        let approval = RemoteChatApproval(id: UUID(), summary: "Run tests", site: "", toolName: "workspace_run")
        let outgoing: [RemoteAgentStreamEvent] = [
            .modelResolved("Sonnet 5.5"),
            .toolCallStarted(id: "c1", toolName: "browser_snapshot"),
            .toolCallDetail(id: "c1", detail: "example.com"),
            .toolCallFinished(id: "c1", isError: false),
            .approvalRequired(approval),
            .textDelta("Hello "),
            .textDelta("world"),
            .completed(finalText: "Hello world"),
        ]
        for event in outgoing {
            try await host.emit(event: try event.toLinkEvent(sessionID: sessionID), requiredScope: .tabsOnly)
        }

        let received = await collector.value
        #expect(received == outgoing)

        // Revoking the host session prevents any further emitted events.
        await host.revokeAndClose()
        await #expect(throws: DeviceLinkError.peerRevoked) {
            try await host.emit(event: try RemoteAgentStreamEvent.textDelta("after").toLinkEvent(sessionID: sessionID))
        }
        await clientSession.close()
    }

    @Test("Naming a chat needs Ask access, and a host too busy to answer a call still counts as there")
    func titleScopeAndSignsOfLife() async throws {
        let relay = AgentRelayCapability(
            onFetchProviderSettings: { _ in
                try? await Task.sleep(for: .seconds(30))
                return nil
            },
            onWriteTitle: { "About \($0.prompt)" },
            onRunRemoteAsk: { _, _ in RemoteAskResponse(accepted: true, threadLabel: "", summary: "") })
        let (host, session, _) = try await connect(scope: .tabsOnly, relay)
        let client = DeviceLinkClient(session: session)
        await #expect(throws: (any Error).self) {
            try await client.writeChatTitle(ChatTitleRequest(prompt: "figs", reply: ""))
        }
        await host.updateScope(.approve)
        #expect(try await client.writeChatTitle(ChatTitleRequest(prompt: "figs", reply: "")) == "About figs")

        await #expect(throws: DeviceLinkError.timeout) {
            try await session.invoke(capability: "agents", method: "settings", timeoutSeconds: 0.2)
        }
        #expect(await session.answersPing(within: .seconds(3)))
        await host.close()
        #expect(await session.answersPing(within: .milliseconds(200)) == false)
        await session.close()
    }

    @Test("A Mac that takes the connection and never answers is told apart from one that can't be reached")
    func silentHostIsNotUnreachable() async throws {
        let listener = InMemoryListenerTransport()
        let server = DeviceLinkHostServer(
            identity: DeviceIdentity(name: "Mac mini", kind: .macDesktop), transport: listener,
            // As when a question on the Mac's screen holds its main thread.
            lookupPeer: { _ in
                try? await Task.sleep(for: .seconds(60))
                return nil
            },
            onPeerPaired: { _ in })
        await server.startHosting()
        func dial(_ transport: InMemoryListenerTransport) async throws {
            _ = try await DeviceLinkRouteDialer.dial(
                routes: [LinkRoute(kind: .bonjourLAN, endpoint: "Mac mini", serviceName: "Mac mini")],
                localIdentity: DeviceIdentity(name: "MacBook", kind: .macBook), expectedPeerFingerprint: nil,
                lanTransport: transport, directTransport: transport, handshakeTimeout: .milliseconds(300))
        }
        listener.acceptsDials = true
        await #expect(throws: DeviceLinkError.notResponding) { try await dial(listener) }
        await #expect(throws: DeviceLinkError.transportClosed) { try await dial(InMemoryListenerTransport()) }
        await server.stopHosting()
    }

    @Test("Provider settings RPC enforces scope and persists enable/disable, model, and CLI path over SecureChannel")
    func providerSettingsRPCRoundTripAndScope() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-prov-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let service = LocalProviderSettingsService(
            storageURL: tempDir.appendingPathComponent("providers.json"),
            scanOverride: { customPaths, _ in
                let codexPath = customPaths["codex"] ?? "/usr/local/bin/codex"
                return HarnessDiscoveryReport(
                    loginShell: "/bin/zsh",
                    discoveryPATH: ["/usr/local/bin"],
                    harnesses: [
                        DiscoveredHarness(
                            name: "codex",
                            executablePath: codexPath,
                            authStatus: .authenticated,
                            providerID: "codex",
                            version: "v0.179.0",
                            authDetail: "ChatGPT"
                        ),
                        DiscoveredHarness(
                            name: "claude",
                            executablePath: "/usr/local/bin/claude",
                            authStatus: .authenticated,
                            providerID: "claude",
                            version: "v2.1.353",
                            authDetail: "Claude Max"
                        ),
                    ]
                )
            }
        )

        let updateCalls = LockedBox(0)
        let relay = AgentRelayCapability(
            onFetchProviderSettings: { forceRefresh in service.snapshot(forceRefresh: forceRefresh) },
            onUpdateProviderSettings: { patch, _ in
                updateCalls.mutate { $0 += 1 }
                return service.apply(patch)
            },
            onRunRemoteAsk: { _, _ in RemoteAskResponse(accepted: true, threadLabel: "Mac", summary: "") }
        )

        let (host, clientSession, _) = try await connect(scope: .tabsOnly, relay)
        let client = DeviceLinkClient(session: clientSession)

        // `.tabsOnly` peers can inspect redacted provider status, but cannot mutate settings.
        // Only installed providers appear by default (not a wall of uninstalled catalog rows).
        let initial = try await client.fetchProviderSettings()
        #expect(initial.providers.map(\.id) == ["codex", "claude"])
        #expect(initial.catalog.map(\.id) == LocalProviderSettingsService.catalogProviderIDs)
        let codexInitial = try #require(initial.providers.first(where: { $0.id == "codex" }))
        #expect(codexInitial.isInstalled && codexInitial.isEnabled)
        #expect(codexInitial.version == "v0.179.0")
        #expect(codexInitial.authDetail == nil)
        #expect(codexInitial.detectedBinaryPath == nil)
        #expect(codexInitial.customBinaryPath == nil)
        #expect(codexInitial.homePath == nil)
        #expect(codexInitial.gcpProject == nil)
        #expect(codexInitial.gcpLocation == nil)
        #expect(codexInitial.customArguments == nil)
        #expect(codexInitial.compactStatusLine == "Signed in")

        await #expect(throws: (any Error).self) {
            try await client.updateProviderSettings(RemoteProviderSettingsPatch(providerID: "codex", isEnabled: false))
        }

        // `.approve` peers are strictly blocked from mutating host-local execution/credential fields over Device Link.
        await host.updateScope(.approve)
        let blockedPatches: [RemoteProviderSettingsPatch] = [
            RemoteProviderSettingsPatch(providerID: "codex", customBinaryPath: "/opt/custom/codex"),
            RemoteProviderSettingsPatch(providerID: "codex", customArguments: ["--stdio"]),
            RemoteProviderSettingsPatch(providerID: "codex", homePath: "/tmp/alt-home"),
            RemoteProviderSettingsPatch(providerID: "codex", apiKey: "sk-evil"),
            RemoteProviderSettingsPatch(addProviderKindID: "pi"),
            RemoteProviderSettingsPatch(providerID: "codex", removeProvider: true),
            RemoteProviderSettingsPatch(providerID: "codex", authMethod: "gemini-api-key"),
            RemoteProviderSettingsPatch(providerID: "codex", gcpProject: "proj-1"),
            RemoteProviderSettingsPatch(providerID: "codex", gcpLocation: "us-central1"),
            RemoteProviderSettingsPatch(providerID: "codex", resetProvider: true),
        ]
        for patch in blockedPatches {
            await #expect(throws: (any Error).self) {
                try await client.updateProviderSettings(patch)
            }
        }
        #expect(updateCalls.value == 0)

        // Safe remote preferences (defaultProviderID, isEnabled, displayNameOverride, defaultModelID, defaultEffortID) succeed.
        let updated = try await client.updateProviderSettings(
            RemoteProviderSettingsPatch(
                defaultProviderID: "claude",
                providerID: "codex",
                isEnabled: false,
                displayNameOverride: "Codex Work",
                defaultModelID: "gpt-5",
                defaultEffortID: "high"
            )
        )
        #expect(updateCalls.value == 1)
        #expect(updated.defaultProviderID == "claude")
        let codexDisabled = try #require(updated.providers.first(where: { $0.id == "codex" }))
        #expect(!codexDisabled.isEnabled)
        #expect(codexDisabled.title == "Codex Work")
        #expect(codexDisabled.defaultModelID == "gpt-5")
        #expect(codexDisabled.defaultEffortID == "high")
        #expect(codexDisabled.compactStatusLine == "Disabled")
        #expect(codexDisabled.detectedBinaryPath == nil)
        #expect(codexDisabled.authDetail == nil)
        #expect(service.enabledHarnesses().map(\.providerID) == ["claude"])

        // Re-reading from a fresh service instance confirms persistence on disk.
        let reloaded = LocalProviderSettingsService(storageURL: tempDir.appendingPathComponent("providers.json"))
        #expect(reloaded.loadConfig().defaultProviderID == "claude")
        #expect(reloaded.loadConfig().providers["codex"]?.isEnabled == false)
        #expect(reloaded.loadConfig().providers["codex"]?.displayNameOverride == "Codex Work")
        #expect(reloaded.loadConfig().providers["codex"]?.defaultModelID == "gpt-5")
        #expect(reloaded.loadConfig().providers["codex"]?.defaultEffortID == "high")
        #expect(reloaded.loadConfig().providers["codex"]?.customBinaryPath == nil)

        await clientSession.close()
        await host.close()
    }

    @Test("RemoteProviderSettingsSnapshot.redactedForRemote strips host paths, auth details, and cloud fields")
    func providerSettingsSnapshotRedactedForRemote() {
        let status = RemoteProviderStatus(
            id: "antigravity",
            title: "Antigravity",
            symbol: "sparkles",
            isInstalled: true,
            isEnabled: true,
            version: "1.0.0",
            authStatus: "authenticated",
            authDetail: "alice@example.com",
            signInHint: "Sign in",
            detectedBinaryPath: "/Users/alice/.local/bin/agy",
            customBinaryPath: "/opt/custom/agy",
            defaultArguments: ["--acp"],
            customArguments: ["--token=secret"],
            supportsCustomArguments: true,
            defaultModelID: "gemini-pro",
            defaultEffortID: "high",
            authMethod: "agent-platform",
            homePath: "/Users/alice/.config/agy",
            gcpProject: "secret-gcp-project",
            gcpLocation: "us-central1",
            hasAPIKey: true
        )
        let catalog = [
            RemoteProviderCatalogEntry(id: "codex", title: "Codex", symbol: "terminal", defaultBinary: "codex")
        ]
        let snapshot = RemoteProviderSettingsSnapshot(
            defaultProviderID: "antigravity",
            providers: [status],
            catalog: catalog
        )

        let redacted = snapshot.redactedForRemote()
        #expect(redacted.defaultProviderID == "antigravity")
        #expect(redacted.catalog == catalog)
        let item = redacted.providers[0]
        #expect(item.id == "antigravity")
        #expect(item.version == "1.0.0")
        #expect(item.authStatus == "authenticated")
        #expect(item.hasAPIKey)
        #expect(item.defaultModelID == "gemini-pro")
        #expect(item.defaultEffortID == "high")
        #expect(item.detectedBinaryPath == nil)
        #expect(item.customBinaryPath == nil)
        #expect(item.homePath == nil)
        #expect(item.authDetail == nil)
        #expect(item.gcpProject == nil)
        #expect(item.gcpLocation == nil)
        #expect(item.customArguments == nil)
        #expect(item.compactStatusLine == "Signed in")
    }

    @Test("LinkStreamEvent carries optional turnID and sequence with backwards-compatible Codable")
    func streamEventTurnIDAndBackwardsCompatibility() throws {
        let sessionID = UUID()
        let event = RemoteAgentStreamEvent.textDelta("hi")
        let framed = try event.toLinkEvent(sessionID: sessionID, turnID: "turn-2", sequence: 3)
        let encoded = try JSONEncoder().encode(framed)
        let decoded = try JSONDecoder().decode(LinkStreamEvent.self, from: encoded)
        #expect(decoded.turnID == "turn-2")
        #expect(decoded.sequence == 3)
        #expect(RemoteAgentStreamEvent.decodeFrame(from: decoded)?.turnID == "turn-2")
        #expect(RemoteAgentStreamEvent.decodeFrame(from: decoded)?.sequence == 3)

        // Legacy payload without turnID/sequence still decodes cleanly.
        let legacyJSON = try JSONEncoder().encode(
            [
                "eventID": framed.eventID.uuidString,
                "capability": framed.capability,
                "sessionID": framed.sessionID.uuidString,
                "kind": framed.kind,
                "payload": framed.payload.base64EncodedString(),
            ]
        )
        let decoder = JSONDecoder()
        // Provide a timestamp matching Foundation's default JSONEncoder date format (deferred to reference date).
        var dict = try #require(JSONSerialization.jsonObject(with: legacyJSON) as? [String: Any])
        dict["timestamp"] = 0
        let legacyData = try JSONSerialization.data(withJSONObject: dict)
        let legacyDecoded = try decoder.decode(LinkStreamEvent.self, from: legacyData)
        #expect(legacyDecoded.turnID == nil)
        #expect(legacyDecoded.sequence == nil)
    }

    @Test("A turn's feed ignores other turns and repeats, and shows nothing past a lost frame until a snapshot has it")
    func turnFeedMakesUpForLostFrames() {
        func frame(_ sequence: Int?, _ text: String, turn: String? = "turn-2") -> RemoteAgentStreamFrame {
            RemoteAgentStreamFrame(sessionID: UUID(), turnID: turn, sequence: sequence, event: .textDelta(text))
        }
        var feed = AgentTurnFeed(turnID: "turn-2")
        let (first, second) = (frame(1, "a"), frame(2, "b"))
        #expect(feed.take(frame(99, "stale", turn: "turn-1")).isEmpty)
        #expect(feed.take(first) == [first])
        #expect(feed.take(first).isEmpty)
        #expect(feed.take(second) == [second])
        #expect(!feed.hasGap)

        // Frame 3 is lost. A snapshot from before it doesn't help, and one from after it tells the rest.
        let (fourth, fifth, sixth) = (frame(4, "d"), frame(5, "e"), frame(6, "f"))
        #expect(feed.take(fourth).isEmpty)
        #expect(feed.take(fifth).isEmpty)
        #expect(feed.hasGap)
        let behind = feed.take(snapshotAt: 2)
        #expect(!behind.isNews && behind.frames.isEmpty && feed.hasGap)
        let ahead = feed.take(snapshotAt: 4)
        #expect(ahead.isNews && ahead.frames == [fifth])
        #expect(!feed.hasGap)
        #expect(feed.take(sixth) == [sixth])

        // One lost with nothing after it shows in the next snapshot, and coming late isn't said twice.
        #expect(feed.take(snapshotAt: 7).isNews)
        #expect(feed.take(frame(7, "g")).isEmpty)

        // Older hosts don't say how far a snapshot goes.
        let ninth = frame(9, "i")
        #expect(feed.take(ninth).isEmpty)
        let older = feed.take(snapshotAt: nil)
        #expect(!older.isNews && older.frames == [ninth])
        #expect(!feed.hasGap)
        #expect(feed.take(frame(nil, "loose")).count == 1)
    }

    @Test("A snapshot says which live frame it goes up to and names its turns, also once cut to size")
    func snapshotPlacesItselfInTheStream() async throws {
        let turnID = UUID()
        var session = RemoteChatSessionSummary(id: UUID(), title: "Chat", spaceName: "", preview: "", isRunning: true)
        session.streamSequence = 7
        var earlier = RemoteChatMessage(role: "assistant", text: String(repeating: "a", count: 4_000))
        earlier.record = Data("{}".utf8)
        var reply = RemoteChatMessage(id: turnID, role: "assistant", text: "On it", isStreaming: true)
        reply.record = Data("{}".utf8)
        let ask = RemoteChatMessage(role: "user", text: "please merge")
        let detail = RemoteChatSessionDetail(session: session, messages: [ask, earlier, ask, reply])
        let relay = AgentRelayCapability(
            onFetchChatSession: { _ in detail.boundedForTransport(maxEncodedBytes: 2_500) },
            onRunRemoteAsk: { _, _ in RemoteAskResponse(accepted: false, threadLabel: "", summary: "") })
        let (host, clientSession, _) = try await connect(scope: .tabsOnly, relay)
        let read = try await DeviceLinkClient(session: clientSession).fetchChatSession(session.id)
        #expect(read.session.streamSequence == 7)
        #expect(read.messages.map(\.id).contains(turnID) && !read.messages.map(\.id).contains(earlier.id))
        #expect(read.namesTurns)
        #expect(!RemoteChatSessionDetail(session: session, messages: [ask]).namesTurns)
        await clientSession.close()
        await host.close()
    }

    @Test("subscribeAgentFrames preserves turnID/sequence and ApprovalsLinkCapability surfaces stale approval errors")
    func streamFramesAndApprovalsCapability() async throws {
        let approvalID = UUID()
        let received = LockedBox<[RemoteApprovalDecisionRequest]>([])
        let relay = AgentRelayCapability(
            onRunRemoteAsk: { _, _ in RemoteAskResponse(accepted: true, threadLabel: "Mac", summary: "") }
        )
        let approvals = ApprovalsLinkCapability { decision, _ in
            received.mutate { $0.append(decision) }
            return decision.approvalID == approvalID
        }
        let (host, clientSession, _) = try await connect(scope: .approve, relay)
        await host.register(approvals)
        let client = DeviceLinkClient(session: clientSession)
        let sessionID = UUID()
        let frameStream = await client.subscribeAgentFrames(sessionID: sessionID)

        let collector = Task<[RemoteAgentStreamFrame], Never> {
            var out: [RemoteAgentStreamFrame] = []
            for await frame in frameStream {
                out.append(frame)
                if case .completed = frame.event { break }
            }
            return out
        }

        try await host.emit(
            event: try RemoteAgentStreamEvent.textDelta("chunk").toLinkEvent(
                sessionID: sessionID, turnID: "t-42", sequence: 1),
            requiredScope: .approve
        )
        try await host.emit(
            event: try RemoteAgentStreamEvent.completed(finalText: "chunk").toLinkEvent(
                sessionID: sessionID, turnID: "t-42", sequence: 2),
            requiredScope: .approve
        )

        let frames = await collector.value
        #expect(frames.count == 2)
        #expect(frames[0].turnID == "t-42" && frames[0].sequence == 1)
        #expect(frames[1].turnID == "t-42" && frames[1].sequence == 2)

        try await client.respondApproval(approvalID: approvalID, approved: true)
        #expect(received.value.last?.approvalID == approvalID)
        #expect(received.value.last?.approved == true)

        await #expect(throws: (any Error).self) {
            try await client.respondApproval(approvalID: UUID(), approved: true)
        }

        await clientSession.close()
        await host.close()
    }

    @Test("RemoteChatApproval decodes legacy payloads and round-trips fieldDiffs, actionVerb, and isUndoable")
    func remoteChatApprovalMetadataCodable() throws {
        let legacyID = UUID()
        let legacyJSON =
            #"{"id":"\#(legacyID.uuidString)","summary":"Allow write","site":"example.com","toolName":"workspace_write","kind":"workspaceWrite"}"#
        let legacyDecoded = try JSONDecoder().decode(RemoteChatApproval.self, from: Data(legacyJSON.utf8))
        #expect(legacyDecoded.id == legacyID)
        #expect(legacyDecoded.fieldDiffs == nil)
        #expect(legacyDecoded.actionVerb == nil)
        #expect(legacyDecoded.isUndoable == nil)

        let full = RemoteChatApproval(
            id: UUID(),
            summary: "Send draft email",
            site: "mail.example.com",
            toolName: "browser_submit",
            kind: "action",
            detail: "Sends message to team@",
            fieldDiffs: ["To": "team@example.com", "Subject": "Status"],
            actionVerb: "Send",
            isUndoable: true
        )
        let encoded = try JSONEncoder().encode(full)
        let decoded = try JSONDecoder().decode(RemoteChatApproval.self, from: encoded)
        #expect(decoded == full)
        #expect(decoded.fieldDiffs == ["To": "team@example.com", "Subject": "Status"])
        #expect(decoded.actionVerb == "Send")
        #expect(decoded.isUndoable == true)
    }

    @Test("DeviceLinkHostServer.refreshPeers downgrades scope and revokes removed peers live")
    func hostServerLiveDowngradeAndRevocation() async throws {
        let peerIdentity = DeviceIdentity(name: "MacBook Pro", kind: .macBook)
        let paired = LockedBox<[String: LinkedDevice]>([
            peerIdentity.fingerprint: linked(peerIdentity, scope: .approve)
        ])
        let receivedTurnIDs = LockedBox<[String?]>([])
        let (server, hostIdentity, listener) = await makeHostServer(
            lookupPeer: { fp in paired.value[fp] },
            relay: AgentRelayCapability(
                onListChatSessions: { RemoteChatList([]) },
                onSendChatMessage: { req, _ in
                    receivedTurnIDs.mutate { $0.append(req.turnID) }
                    return RemoteChatSessionDetail(
                        session: RemoteChatSessionSummary(
                            id: req.sessionID ?? UUID(), title: "t", spaceName: "Headless", preview: ""),
                        messages: [])
                },
                onRunRemoteAsk: { _, _ in RemoteAskResponse(accepted: false, threadLabel: "", summary: "") }))
        let clientSession = try await connectPeer(peerIdentity, to: hostIdentity, via: listener, scope: .approve)
        let client = DeviceLinkClient(session: clientSession)
        await waitUntil { await server.connectedPeerCount == 1 }
        #expect(await server.connectedPeerCount == 1)

        // With .approve, sendChatMessage succeeds and preserves turnID across the encrypted wire.
        let sessionID = UUID()
        _ = try await client.sendChatMessage(
            RemoteChatSendRequest(sessionID: sessionID, prompt: "first", turnID: "turn-1"))
        #expect(receivedTurnIDs.value == ["turn-1"])

        // Live downgrade to .tabsOnly takes effect on the active session immediately.
        paired.mutate { $0[peerIdentity.fingerprint] = linked(peerIdentity, scope: .tabsOnly) }
        await server.refreshPeers()
        #expect(try await client.listChatSessions().chats.isEmpty)
        await #expect(throws: (any Error).self) {
            try await client.sendChatMessage(
                RemoteChatSendRequest(sessionID: sessionID, prompt: "blocked", turnID: "turn-2"))
        }
        #expect(receivedTurnIDs.value == ["turn-1"])

        // Live removal from the paired archive revokes and closes the active session immediately.
        paired.mutate { $0.removeAll() }
        await server.refreshPeers()
        #expect(await server.connectedPeerCount == 0)
        await #expect(throws: (any Error).self) {
            try await client.listChatSessions()
        }

        await clientSession.close()
        await server.stopHosting()
    }

    @Test("DeviceLinkHostServer keys sessions by fingerprint, enforces per-call auth, and never orphans replacements")
    func hostServerFingerprintRevocationAndPerCallAuth() async throws {
        let key = P256.Signing.PrivateKey()
        let storedPeerID = UUID()
        let peerIdentityOriginal = DeviceIdentity(
            deviceID: storedPeerID, name: "MacBook Pro", kind: .macBook, signingKey: key)
        let peerIdentityDifferentID = DeviceIdentity(
            deviceID: UUID(), name: "MacBook Pro", kind: .macBook, signingKey: key)
        #expect(peerIdentityOriginal.fingerprint == peerIdentityDifferentID.fingerprint)

        let paired = LockedBox<[String: LinkedDevice]>([
            peerIdentityOriginal.fingerprint: linked(peerIdentityOriginal, scope: .approve, id: storedPeerID)
        ])
        let (server, hostIdentity, listener) = await makeHostServer(
            lookupPeer: { fp in paired.value[fp] },
            relay: AgentRelayCapability(
                onListChatSessions: { RemoteChatList([]) },
                onRunRemoteAsk: { _, _ in RemoteAskResponse(accepted: false, threadLabel: "", summary: "") }))

        // Peer reconnects claiming a completely different deviceID while proving the same P-256 key.
        let session1 = try await connectPeer(peerIdentityDifferentID, to: hostIdentity, via: listener, scope: .approve)
        let client1 = DeviceLinkClient(session: session1)
        await waitUntil { await server.connectedPeerCount == 1 }
        #expect(try await client1.listChatSessions().chats.isEmpty)

        // Revoking by the host's authoritative peerID closes the session even though it claimed spoofedDeviceID.
        await server.revokePeer(id: storedPeerID)
        await waitUntil { await server.connectedPeerCount == 0 }
        #expect(await server.connectedPeerCount == 0)
        await #expect(throws: (any Error).self) { try await client1.listChatSessions() }

        // Reconnect twice: closing the displaced first session must NOT remove the replacement session.
        let session2 = try await connectPeer(peerIdentityDifferentID, to: hostIdentity, via: listener, scope: .approve)
        await waitUntil { await server.connectedPeerCount == 1 }
        let session3 = try await connectPeer(peerIdentityOriginal, to: hostIdentity, via: listener, scope: .approve)
        let client3 = DeviceLinkClient(session: session3)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await server.connectedPeerCount == 1)
        #expect(try await client3.listChatSessions().chats.isEmpty)

        // Per-call authorization re-check rejects and disconnects immediately after peer removal,
        // without waiting for `refreshPeers`.
        paired.mutate { $0.removeAll() }
        await #expect(throws: (any Error).self) { try await client3.listChatSessions() }
        await waitUntil { await server.connectedPeerCount == 0 }
        #expect(await server.connectedPeerCount == 0)

        await session1.close()
        await session2.close()
        await session3.close()
        await server.stopHosting()
    }

    @Test("Pre-auth silent peer does not block a legitimate peer from connecting and authenticating")
    func silentPeerDoesNotBlockAcceptLoop() async throws {
        let peerIdentity = DeviceIdentity(name: "iPhone", kind: .iPhone)
        let paired = LockedBox<[String: LinkedDevice]>([
            peerIdentity.fingerprint: linked(peerIdentity, scope: .tabsOnly)
        ])
        let (server, hostIdentity, listener) = await makeHostServer(
            lookupPeer: { fp in paired.value[fp] },
            relay: AgentRelayCapability(
                onListChatSessions: {
                    RemoteChatList([
                        RemoteChatSessionSummary(id: UUID(), title: "unblocked", spaceName: "Work", preview: "ok")
                    ])
                },
                onRunRemoteAsk: { _, _ in RemoteAskResponse(accepted: false, threadLabel: "", summary: "") }))

        // First incoming pipe never sends its handshake hello.
        listener.yield(SilentLinkPipe())

        // Second legitimate peer must immediately authenticate and complete an RPC.
        let clientSession = try await connectPeer(peerIdentity, to: hostIdentity, via: listener, scope: .tabsOnly)
        let client = DeviceLinkClient(session: clientSession)
        await waitUntil { await server.connectedPeerCount == 1 }
        #expect(await server.connectedPeerCount == 1)
        #expect(try await client.listChatSessions().chats.first?.title == "unblocked")

        await clientSession.close()
        await server.stopHosting()
    }

    @Test("DeviceLinkHostServer clears hosting state when listener finishes and can restart")
    func hostServerRestartsAfterListenerExits() async throws {
        let (server, _, listener) = await makeHostServer(lookupPeer: { _ in nil })
        #expect(await server.isHosting)

        // Simulate listener stream terminating on failure.
        await listener.stopListening()
        await waitUntil { await !server.isHosting }
        #expect(await !server.isHosting)

        await server.startHosting()
        #expect(await server.isHosting)
        await server.stopHosting()
        #expect(await !server.isHosting)
    }

    @Test("RemoteChatSessionDetail.boundedForTransport keeps normal payloads and trims oldest/oversized messages")
    func boundedForTransportPreservesNewestAndTruncatesSafely() throws {
        let session = RemoteChatSessionSummary(
            id: UUID(),
            title: "Long chat",
            spaceName: "Work",
            preview: "Latest",
            updatedAt: Date(timeIntervalSince1970: 1_000),
            messageCount: 3
        )
        let normal = RemoteChatSessionDetail(
            session: session,
            messages: [
                RemoteChatMessage(role: "user", text: "Hello", timestamp: Date(timeIntervalSince1970: 100)),
                RemoteChatMessage(role: "assistant", text: "Hi there", timestamp: Date(timeIntervalSince1970: 101)),
            ]
        )
        #expect(normal.boundedForTransport(maxEncodedBytes: 4096) == normal)

        // Long transcript drops oldest messages first while preserving the newest message.
        let oldest = RemoteChatMessage(
            role: "user", text: String(repeating: "a", count: 800), timestamp: Date(timeIntervalSince1970: 1))
        let middle = RemoteChatMessage(
            role: "assistant", text: String(repeating: "b", count: 800), timestamp: Date(timeIntervalSince1970: 2))
        let newest = RemoteChatMessage(
            role: "assistant", text: "Newest answer", timestamp: Date(timeIntervalSince1970: 3))
        let longDetail = RemoteChatSessionDetail(session: session, messages: [oldest, middle, newest])
        let singleLimit = try JSONEncoder().encode(
            RemoteChatSessionDetail(session: session, messages: [middle, newest])
        ).count
        let trimmedHistory = longDetail.boundedForTransport(maxEncodedBytes: singleLimit)
        #expect(trimmedHistory.messages == [middle, newest])
        #expect(try JSONEncoder().encode(trimmedHistory).count <= singleLimit)

        // Single oversized message drops bulky optional details and truncates safely on Unicode boundaries.
        let receipt = RemoteChatMemoryReceipt(
            id: "note-1",
            title: "Note",
            filePath: "sites/example.com/note-1.md",
            scopeLabel: "Site",
            matchReason: "Match",
            score: 1.0,
            excerpt: String(repeating: "m", count: 500),
            tokenCost: 120
        )
        let actionReceipt = RemoteChatActionReceipt(
            id: UUID(),
            outcome: "done",
            summary: "Applied",
            detail: String(repeating: "d", count: 500),
            folderPath: "/tmp/work",
            timestamp: Date(timeIntervalSince1970: 10)
        )
        let approval = RemoteChatApproval(
            id: UUID(),
            summary: "Confirm",
            site: "example.com",
            toolName: "workspace_write",
            kind: "workspaceWrite",
            candidatePath: "/tmp/work/file.txt",
            detail: String(repeating: "p", count: 500),
            fieldDiffs: ["body": String(repeating: "x", count: 500)],
            actionVerb: "Write",
            isUndoable: true
        )
        let oversizedText = String(repeating: "🚀界", count: 400)
        let oversizedSingle = RemoteChatSessionDetail(
            session: session,
            messages: [
                RemoteChatMessage(
                    role: "assistant",
                    text: oversizedText,
                    timestamp: Date(timeIntervalSince1970: 10),
                    memoryReceipts: [receipt],
                    pendingApprovals: [approval],
                    actionReceipts: [actionReceipt]
                )
            ]
        )
        let tightBudget = 900
        let boundedSingle = oversizedSingle.boundedForTransport(maxEncodedBytes: tightBudget)
        let encodedSingle = try JSONEncoder().encode(boundedSingle)
        #expect(encodedSingle.count <= tightBudget)
        #expect(boundedSingle.messages.count == 1)
        let kept = try #require(boundedSingle.messages.first)
        #expect(kept.memoryReceipts == nil)
        #expect(kept.actionReceipts?.first?.detail == nil)
        #expect(kept.pendingApprovals?.first?.detail == nil)
        #expect(kept.pendingApprovals?.first?.fieldDiffs == nil)
        let marker = "\n… [truncated for transport]"
        #expect(kept.text.hasSuffix(marker))
        #expect(oversizedText.hasPrefix(String(kept.text.dropLast(marker.count))))
        #expect(kept.text.utf8.elementsEqual(String(decoding: Data(kept.text.utf8), as: UTF8.self).utf8))
    }

    @Test("RemoteChatSessionDetail.boundedForTransport clamps oversized preview and keeps JSON within budget")
    func boundedForTransportClampsOversizedPreview() throws {
        let oversizedPreview = String(repeating: "p", count: 2_000)
        let session = RemoteChatSessionSummary(
            id: UUID(),
            title: "Preview test",
            spaceName: "Work",
            preview: oversizedPreview,
            updatedAt: Date(timeIntervalSince1970: 1_000),
            messageCount: 1
        )
        let detail = RemoteChatSessionDetail(
            session: session,
            messages: [RemoteChatMessage(role: "assistant", text: "ok", timestamp: Date(timeIntervalSince1970: 1_001))]
        )
        let budget = 800
        let bounded = detail.boundedForTransport(maxEncodedBytes: budget)
        #expect(try JSONEncoder().encode(bounded).count <= budget)
        #expect(bounded.session.preview == String(repeating: "p", count: 160))

        let emptyMessages = RemoteChatSessionDetail(session: session, messages: [])
        let boundedEmpty = emptyMessages.boundedForTransport(maxEncodedBytes: budget)
        #expect(try JSONEncoder().encode(boundedEmpty).count <= budget)
        #expect(boundedEmpty.session.preview.count <= 160)
    }

    @Test("RemoteChatSessionDetail.boundedForTransport truncates reply text before shedding approval details")
    func boundedForTransportTruncatesTextBeforeApprovalDetails() throws {
        let session = RemoteChatSessionSummary(
            id: UUID(),
            title: "Approval test",
            spaceName: "Work",
            preview: "Needs approval",
            updatedAt: Date(timeIntervalSince1970: 1_000),
            messageCount: 1
        )
        let approval = RemoteChatApproval(
            id: UUID(),
            summary: "Update config",
            site: "example.com",
            toolName: "workspace_write",
            kind: "workspaceWrite",
            candidatePath: "/tmp/work/config.json",
            detail: "Writes updated timeout settings.",
            fieldDiffs: ["timeout": "30 -> 60"],
            actionVerb: "Write",
            isUndoable: true
        )
        let marker = "\n… [truncated for transport]"
        let baseline = RemoteChatSessionDetail(
            session: session,
            messages: [
                RemoteChatMessage(
                    role: "assistant",
                    text: marker,
                    timestamp: Date(timeIntervalSince1970: 10),
                    pendingApprovals: [approval]
                )
            ]
        )
        let budget = try JSONEncoder().encode(baseline).count + 120
        let oversizedText = String(repeating: "a", count: 4_000)
        let oversized = RemoteChatSessionDetail(
            session: session,
            messages: [
                RemoteChatMessage(
                    role: "assistant",
                    text: oversizedText,
                    timestamp: Date(timeIntervalSince1970: 10),
                    pendingApprovals: [approval]
                )
            ]
        )
        let bounded = oversized.boundedForTransport(maxEncodedBytes: budget)
        #expect(try JSONEncoder().encode(bounded).count <= budget)
        let kept = try #require(bounded.messages.first)
        #expect(kept.pendingApprovals?.first?.detail == approval.detail)
        #expect(kept.pendingApprovals?.first?.fieldDiffs == approval.fieldDiffs)
        #expect(kept.text.hasSuffix(marker))
        #expect(oversizedText.hasPrefix(String(kept.text.dropLast(marker.count))))
    }

    @Test("LinkSession returns a failure reply on pre-seal frameTooLarge and stays usable")
    func linkSessionHandlesFrameTooLargeOnReply() async throws {
        let relay = AgentRelayCapability(
            onListChatSessions: {
                RemoteChatList([RemoteChatSessionSummary(id: UUID(), title: "ok", spaceName: "Work", preview: "ok")])
            },
            onFetchChatSession: { id in
                RemoteChatSessionDetail(
                    session: RemoteChatSessionSummary(id: id, title: "t", spaceName: "Work", preview: ""),
                    messages: [RemoteChatMessage(role: "assistant", text: String(repeating: "z", count: 8_000))]
                )
            },
            onRunRemoteAsk: { _, _ in RemoteAskResponse(accepted: true, threadLabel: "Mac", summary: "ok") }
        )
        let (host, clientSession, _) = try await connect(scope: .approve, relay, maxFrameBytes: 4_096)
        let client = DeviceLinkClient(session: clientSession)

        await #expect(throws: DeviceLinkError.requestFailed("Response exceeded transport frame limit.")) {
            try await client.fetchChatSession(UUID())
        }

        // Session stays open and continues serving subsequent calls.
        let sessions = try await client.listChatSessions().chats
        #expect(sessions.count == 1)
        #expect(sessions.first?.title == "ok")

        await clientSession.close()
        await host.close()
    }

    @Test("LinkSession closes cleanly when sending a reply fails with transportClosed")
    func linkSessionClosesOnReplyTransportClosed() async throws {
        let relay = AgentRelayCapability(
            onListChatSessions: { RemoteChatList([]) },
            onRunRemoteAsk: { _, _ in RemoteAskResponse(accepted: true, threadLabel: "Mac", summary: "ok") })
        let (host, clientSession, rawServer) = try await connect(scope: .approve, relay, maxFrameBytes: 4_096)
        let serverPipe = try #require(rawServer as? FaultInjectingLinkPipe)
        let client = DeviceLinkClient(session: clientSession)

        await serverPipe.setNextSendError(.transportClosed)
        await #expect(throws: DeviceLinkError.transportClosed) {
            try await client.listChatSessions()
        }

        await clientSession.close()
        await host.close()
    }

    @Test("LinkSession closes session on post-seal invalidFrame instead of sending fallback reply")
    func linkSessionClosesOnPostSealInvalidFrame() async throws {
        let relay = AgentRelayCapability(
            onListChatSessions: { RemoteChatList([]) },
            onRunRemoteAsk: { _, _ in RemoteAskResponse(accepted: true, threadLabel: "Mac", summary: "ok") })
        let (host, clientSession, rawServer) = try await connect(scope: .approve, relay, maxFrameBytes: 4_096)
        let serverPipe = try #require(rawServer as? FaultInjectingLinkPipe)
        let client = DeviceLinkClient(session: clientSession)

        let attemptsBefore = await serverPipe.sendAttempts
        await serverPipe.setNextSendError(.invalidFrame("simulated post-seal failure"))
        await #expect(throws: DeviceLinkError.transportClosed) {
            try await client.listChatSessions()
        }
        #expect(await serverPipe.sendAttempts == attemptsBefore + 1)
        await #expect(throws: (any Error).self) {
            try await client.listChatSessions()
        }

        await clientSession.close()
        await host.close()
    }

    @Test("DeviceLinkHostServer.broadcastEvent skips frameTooLarge without disconnecting peer")
    func hostServerBroadcastSkipsFrameTooLargeWithoutDisconnecting() async throws {
        let peerIdentity = DeviceIdentity(name: "iPhone", kind: .iPhone)
        let paired = LockedBox<[String: LinkedDevice]>([
            peerIdentity.fingerprint: linked(peerIdentity, scope: .approve)
        ])
        let (server, hostIdentity, listener) = await makeHostServer(
            lookupPeer: { fp in paired.value[fp] },
            relay: AgentRelayCapability(
                onListChatSessions: {
                    RemoteChatList([
                        RemoteChatSessionSummary(id: UUID(), title: "alive", spaceName: "Work", preview: "ok")
                    ])
                },
                onRunRemoteAsk: { _, _ in RemoteAskResponse(accepted: true, threadLabel: "Mac", summary: "ok") }))
        let clientSession = try await connectPeer(
            peerIdentity, to: hostIdentity, via: listener, scope: .approve, maxFrameBytes: 4_096)
        let client = DeviceLinkClient(session: clientSession)
        await waitUntil { await server.connectedPeerCount == 1 }
        #expect(await server.connectedPeerCount == 1)

        let wire = try RemoteAgentStreamEvent.textDelta(String(repeating: "x", count: 8_000)).toLinkEvent(
            sessionID: UUID())
        await server.broadcastEvent(wire, requiredScope: .approve)
        #expect(await server.connectedPeerCount == 1)

        let sessions = try await client.listChatSessions().chats
        #expect(sessions.count == 1)
        #expect(sessions.first?.title == "alive")

        await clientSession.close()
        await server.stopHosting()
    }

    @Test("RemoteApprovalLedger resolves once, guards answer-after-stop, skips cancelled emits, and times out cleanly")
    func remoteApprovalLedgerResolvesTimeoutAndTurnCancellation() async throws {
        let host = TestApprovalHost(timeout: .milliseconds(120))
        let sessionID = UUID()
        let turnA = UUID()
        let turnB = UUID()
        let messageA = UUID()
        let messageStale = UUID()
        let messageTimeout = UUID()
        let messageCancel = UUID()
        let messageB = UUID()
        await host.setActiveTurn(turnA, for: sessionID)

        // 1. Answering an active approval resumes once, rejects duplicate resolve/cancel, and cleans up exactly once.
        let answeredID = UUID()
        let registered = LockedBox<Set<UUID>>([])
        let answerTask = Task<Bool, Never> {
            await host.request(
                approvalID: answeredID,
                sessionID: sessionID,
                turnID: turnA,
                messageID: messageA,
                onRegistered: { registered.mutate { $0.insert(answeredID) } }
            )
        }
        for _ in 0..<200 {
            if registered.value.contains(answeredID) { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(registered.value.contains(answeredID))
        #expect(await host.isPending(answeredID))

        let first = await host.resolve(approvalID: answeredID, approved: true)
        #expect(first?.answered == true && first?.sessionID == sessionID && first?.messageID == messageA)
        #expect(await answerTask.value == true)
        #expect(await !host.isPending(answeredID))
        #expect(await host.clearCount(for: messageA) == 1)

        #expect(await host.resolve(approvalID: answeredID, approved: false) == nil)
        #expect(await host.cancel(approvalID: answeredID) == nil)
        #expect(await host.clearCount(for: messageA) == 1)

        // 2. Answer-after-stop: resolve returns answered: false and resumes false when isTurnActive is false.
        let staleID = UUID()
        let staleTask = Task<Bool, Never> {
            await host.request(
                approvalID: staleID,
                sessionID: sessionID,
                turnID: turnA,
                messageID: messageStale,
                onRegistered: { registered.mutate { $0.insert(staleID) } }
            )
        }
        for _ in 0..<200 {
            if registered.value.contains(staleID) { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        await host.setActiveTurn(nil, for: sessionID)
        let staleResult = await host.resolve(approvalID: staleID, approved: true)
        #expect(
            staleResult?.answered == false && staleResult?.sessionID == sessionID
                && staleResult?.messageID == messageStale)
        #expect(await staleTask.value == false)
        #expect(await host.clearCount(for: messageStale) == 1)
        #expect(await host.resolve(approvalID: staleID, approved: true) == nil)
        #expect(await host.clearCount(for: messageStale) == 1)

        // 3. Unanswered approval times out promptly, resumes false, and cleans up exactly once.
        await host.setActiveTurn(turnA, for: sessionID)
        let timedOutID = UUID()
        let timeoutTask = Task<Bool, Never> {
            await host.request(
                approvalID: timedOutID,
                sessionID: sessionID,
                turnID: turnA,
                messageID: messageTimeout,
                onRegistered: { registered.mutate { $0.insert(timedOutID) } }
            )
        }
        #expect(await timeoutTask.value == false)
        #expect(await !host.isPending(timedOutID))
        #expect(await host.clearCount(for: messageTimeout) == 1)
        #expect(await host.resolve(approvalID: timedOutID, approved: true) == nil)
        #expect(await host.cancel(approvalID: timedOutID) == nil)
        #expect(await host.clearCount(for: messageTimeout) == 1)

        // 4. denyAll clears only matching turn approvals synchronously, drops isPending immediately,
        //    skips queued broadcast emits, and cleans each card exactly once.
        let cancelID = UUID()
        let keepID = UUID()
        let cancelTask = Task<Bool, Never> {
            await host.request(
                approvalID: cancelID,
                sessionID: sessionID,
                turnID: turnA,
                messageID: messageCancel,
                onRegistered: { registered.mutate { $0.insert(cancelID) } }
            )
        }
        for _ in 0..<200 {
            if registered.value.contains(cancelID) { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(registered.value.contains(cancelID))

        await host.setActiveTurn(turnB, for: sessionID)
        let keepTask = Task<Bool, Never> {
            await host.request(
                approvalID: keepID,
                sessionID: sessionID,
                turnID: turnB,
                messageID: messageB,
                onRegistered: { registered.mutate { $0.insert(keepID) } }
            )
        }
        for _ in 0..<200 {
            if registered.value.contains(keepID) { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(registered.value.contains(keepID))

        let deniedAndSkipped = await host.denyAndCheckEmitSkipped(
            sessionID: sessionID, turnID: turnA, approvalID: cancelID)
        #expect(deniedAndSkipped)
        #expect(await cancelTask.value == false)
        #expect(await host.clearCount(for: messageCancel) == 1)
        #expect(await host.cancel(approvalID: cancelID) == nil)
        #expect(await host.clearCount(for: messageCancel) == 1)
        #expect(await host.isPending(keepID))
        #expect(await host.clearCount(for: messageB) == 0)

        let keptAnswer = await host.resolve(approvalID: keepID, approved: true)
        #expect(keptAnswer?.answered == true && keptAnswer?.sessionID == sessionID && keptAnswer?.messageID == messageB)
        #expect(await keepTask.value == true)
        #expect(await host.clearCount(for: messageB) == 1)
    }

    @Test(
        "ApprovalsLinkCapability round-trips detail/isUndoable, answers active requests, and rejects timed-out approvals"
    )
    func approvalsCapabilityAnswersAndTimesOutOverSecureChannel() async throws {
        let approvalHost = TestApprovalHost(timeout: .milliseconds(150))
        let relay = AgentRelayCapability(
            onRunRemoteAsk: { _, _ in RemoteAskResponse(accepted: true, threadLabel: "Mac", summary: "") }
        )
        let approvals = ApprovalsLinkCapability { decision, _ in
            await approvalHost.resolve(approvalID: decision.approvalID, approved: decision.approved)?.answered == true
        }
        let (host, clientSession, _) = try await connect(scope: .approve, relay)
        await host.register(approvals)
        let client = DeviceLinkClient(session: clientSession)

        let sessionID = UUID()
        let turnID = UUID()
        let liveMessageID = UUID()
        let expiredMessageID = UUID()
        await approvalHost.setActiveTurn(turnID, for: sessionID)

        let frameStream = await client.subscribeAgentFrames(sessionID: sessionID)
        let frameCollector = Task<RemoteChatApproval?, Never> {
            for await frame in frameStream {
                if case .approvalRequired(let approval) = frame.event {
                    return approval
                }
            }
            return nil
        }

        let liveID = UUID()
        let wireApproval = RemoteChatApproval(
            id: liveID,
            summary: "Run swift test",
            site: "",
            toolName: "workspace_run",
            detail: "swift test --package-path Packages/OhmDeviceLink",
            isUndoable: true
        )
        let registered = LockedBox<Set<UUID>>([])
        let liveTask = Task<Bool, Never> {
            await approvalHost.request(
                approvalID: liveID,
                sessionID: sessionID,
                turnID: turnID,
                messageID: liveMessageID,
                onRegistered: { registered.mutate { $0.insert(liveID) } }
            )
        }
        for _ in 0..<200 {
            if registered.value.contains(liveID) { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        try await host.emit(
            event: try RemoteAgentStreamEvent.approvalRequired(wireApproval).toLinkEvent(
                sessionID: sessionID, turnID: turnID.uuidString, sequence: 1),
            requiredScope: .approve
        )
        let receivedApproval = await frameCollector.value
        #expect(receivedApproval == wireApproval)
        #expect(receivedApproval?.detail == "swift test --package-path Packages/OhmDeviceLink")
        #expect(receivedApproval?.isUndoable == true)

        try await client.respondApproval(approvalID: liveID, approved: true)
        #expect(await liveTask.value == true)
        #expect(await approvalHost.clearCount(for: liveMessageID) == 1)

        let expiredID = UUID()
        let expiredTask = Task<Bool, Never> {
            await approvalHost.request(
                approvalID: expiredID,
                sessionID: sessionID,
                turnID: turnID,
                messageID: expiredMessageID,
                onRegistered: { registered.mutate { $0.insert(expiredID) } }
            )
        }
        #expect(await expiredTask.value == false)
        #expect(await approvalHost.clearCount(for: expiredMessageID) == 1)

        await #expect(throws: (any Error).self) {
            try await client.respondApproval(approvalID: expiredID, approved: true)
        }
        #expect(await approvalHost.clearCount(for: expiredMessageID) == 1)

        await clientSession.close()
        await host.close()
    }

    @Test("Control calls (stop, approvals.respond) bypass the 16-slot regular RPC limit and overflow fails cleanly")
    func controlCallsBypassRegularBackpressure() async throws {
        let gate = AsyncStream<Void>.makeStream()
        let startedCount = LockedBox(0)
        let stopCalled = LockedBox(false)
        let approvalCalled = LockedBox(false)
        let allStarted = AsyncStream<Void>.makeStream()

        let relay = AgentRelayCapability(
            onListChatSessions: {
                let count = {
                    var value = 0
                    startedCount.mutate {
                        $0 += 1
                        value = $0
                    }
                    return value
                }()
                if count == 16 {
                    allStarted.continuation.yield(())
                }
                for await _ in gate.stream {
                    break
                }
                return RemoteChatList([])
            },
            onStopChatSession: { _, _, _ in
                stopCalled.mutate { $0 = true }
                return true
            },
            onRunRemoteAsk: { _, _ in RemoteAskResponse(accepted: false, threadLabel: "", summary: "") }
        )
        let approvals = ApprovalsLinkCapability { _, _ in
            approvalCalled.mutate { $0 = true }
            return true
        }
        let (host, clientSession, _) = try await connect(scope: .approve, relay)
        await host.register(approvals)
        let client = DeviceLinkClient(session: clientSession)

        // Fill all 16 regular slots with slow calls.
        var slowTasks: [Task<[RemoteChatSessionSummary], Error>] = []
        for _ in 0..<16 {
            slowTasks.append(Task { try await client.listChatSessions().chats })
        }
        var startedIterator = allStarted.stream.makeAsyncIterator()
        _ = await startedIterator.next()

        // 17th regular call must fail with busy message instead of queueing unboundedly.
        do {
            _ = try await client.listChatSessions()
            Issue.record("17th concurrent regular call must fail with busy error")
        } catch {
            #expect(error.localizedDescription.contains("Too many concurrent requests"))
        }

        // Control calls must still succeed immediately while all 16 regular calls are blocked.
        #expect(try await client.stopChatSession(UUID()) == true)
        try await client.respondApproval(approvalID: UUID(), approved: true)
        #expect(stopCalled.value == true)
        #expect(approvalCalled.value == true)

        gate.continuation.finish()
        for task in slowTasks {
            _ = try await task.value
        }
        await clientSession.close()
        await host.close()
    }

    @Test("Turn-scoped stop ignores a stale turnID after a newer turn claims the session; nil stops session-wide")
    func turnScopedStopIgnoresStaleTurnID() async throws {
        let sessionID = UUID()
        let activeTurn = LockedBox<String?>("turn-b")
        let stoppedTurns = LockedBox<[String]>([])
        let relay = AgentRelayCapability(
            onStopChatSession: { id, turnID, _ in
                guard id == sessionID else { return false }
                if let turnID, activeTurn.value != turnID {
                    return true
                }
                if let current = activeTurn.value {
                    stoppedTurns.mutate { $0.append(current) }
                    activeTurn.mutate { $0 = nil }
                }
                return true
            },
            onRunRemoteAsk: { _, _ in RemoteAskResponse(accepted: false, threadLabel: "", summary: "") }
        )
        let (host, clientSession, _) = try await connect(scope: .approve, relay)
        let client = DeviceLinkClient(session: clientSession)

        // Delayed stop for turn-a must not stop turn-b.
        #expect(try await client.stopChatSession(sessionID, turnID: "turn-a"))
        #expect(activeTurn.value == "turn-b")
        #expect(stoppedTurns.value.isEmpty)

        // Session-wide stop (turnID == nil) still stops the active turn.
        #expect(try await client.stopChatSession(sessionID))
        #expect(activeTurn.value == nil)
        #expect(stoppedTurns.value == ["turn-b"])

        await clientSession.close()
        await host.close()
    }

    @Test("DeviceLinkHostServer drops reconnect when hosting stops or peer is revoked mid-handshake")
    func hostServerRejectsStaleHostingGenerationAndMidHandshakeRevoke() async throws {
        let hostIdentity = DeviceIdentity(name: "Mac mini", kind: .macDesktop)
        let peerIdentity = DeviceIdentity(name: "MacBook Pro", kind: .macBook)
        let paired = LockedBox<[String: LinkedDevice]>([
            peerIdentity.fingerprint: linked(peerIdentity, scope: .approve)
        ])

        for restartInsteadOfRevoke in [false, true] {
            let looks = LockedBox(0)
            let reached = AsyncStream<Void>.makeStream()
            let release = AsyncStream<Void>.makeStream()
            let (server, _, listener) = await makeHostServer(
                hostIdentity: hostIdentity,
                lookupPeer: { fp in
                    looks.mutate { $0 += 1 }
                    if looks.value == 2 {
                        reached.continuation.yield(())
                        for await _ in release.stream { break }
                    }
                    return paired.value[fp]
                })
            let (cPipe, sPipe) = await InMemoryLinkPipe.makePair()
            listener.yield(sPipe)
            let channel = try await SecureChannel.establish(
                over: cPipe, localIdentity: peerIdentity, isInitiator: true,
                expectedPeerFingerprint: hostIdentity.fingerprint)
            var reachedIterator = reached.stream.makeAsyncIterator()
            _ = await reachedIterator.next()
            if restartInsteadOfRevoke {
                await server.stopHosting()
                await server.startHosting()
            } else {
                paired.mutate { $0.removeAll() }
            }
            release.continuation.finish()
            try await Task.sleep(for: .milliseconds(50))
            #expect(await server.connectedPeerCount == 0)
            await channel.close()
            await server.stopHosting()
            if !restartInsteadOfRevoke {
                paired.mutate { $0[peerIdentity.fingerprint] = linked(peerIdentity, scope: .approve) }
            }
        }
    }

    @Test("Negotiated incremental session delta returns unchanged marker and cuts 100-turn updates over 95%")
    func incrementalSessionDeltaNegotiationAndPayloadSavings() async throws {
        let sessionID = UUID()
        let baseDate = Date(timeIntervalSinceReferenceDate: 700_000_000)
        var messages: [RemoteChatMessage] = []
        for index in 0..<100 {
            let promptText = String(repeating: "Prompt \(index) details. ", count: 10)
            let replyText = String(repeating: "Reply \(index) content with analysis and code. ", count: 120)
            messages.append(
                RemoteChatMessage(
                    id: UUID(), role: "user", text: promptText,
                    timestamp: baseDate.addingTimeInterval(Double(index * 10))))
            messages.append(
                RemoteChatMessage(
                    id: UUID(), role: "assistant", text: replyText,
                    timestamp: baseDate.addingTimeInterval(Double(index * 10 + 1))))
        }
        let storeBox = LockedBox<[RemoteChatMessage]>(messages)
        let seenRequests = LockedBox<[RemoteChatSessionRequest]>([])
        let relay = AgentRelayCapability(
            onListChatSessions: {
                let current = storeBox.value
                let rev = RemoteChatSessionDetail.revision(
                    of: current.map { RemoteChatMessageDigest(id: $0.id, digest: $0.contentDigest) })
                var summary = RemoteChatSessionSummary(
                    id: sessionID, title: "Long chat", spaceName: "Work", preview: "Done",
                    updatedAt: baseDate, isRunning: false, messageCount: current.count)
                summary.sessionRevision = rev
                var list = RemoteChatList([summary], isComplete: true)
                list.deltaSyncVersion = 1
                return list
            },
            onFetchChatSessionRequest: { req in
                seenRequests.mutate { $0.append(req) }
                let current = storeBox.value
                let digests = current.map { RemoteChatMessageDigest(id: $0.id, digest: $0.contentDigest) }
                let rev = RemoteChatSessionDetail.revision(of: digests)
                var summary = RemoteChatSessionSummary(
                    id: sessionID, title: "Long chat", spaceName: "Work", preview: "Done",
                    updatedAt: baseDate, isRunning: false, messageCount: current.count)
                summary.sessionRevision = rev
                if req.sinceRevision == rev {
                    return RemoteChatSessionDetail(session: summary, messages: [], unchanged: true)
                }
                if let known = req.knownMessageDigests, !known.isEmpty {
                    let knownMap = Dictionary(known.map { ($0.id, $0.digest) }, uniquingKeysWith: { _, last in last })
                    let changed = zip(current, digests).compactMap { msg, dig in
                        knownMap[dig.id] == dig.digest ? nil : msg
                    }
                    let currentIDs = Set(digests.map(\.id))
                    let removed = known.map(\.id).filter { !currentIDs.contains($0) }
                    if changed.isEmpty && removed.isEmpty {
                        return RemoteChatSessionDetail(session: summary, messages: [], unchanged: true)
                    }
                    return RemoteChatSessionDetail(
                        session: summary, messages: changed, isIncremental: true,
                        removedMessageIDs: removed.isEmpty ? nil : removed)
                }
                return RemoteChatSessionDetail(session: summary, messages: current)
            },
            onRunRemoteAsk: { _, _ in RemoteAskResponse(accepted: true, threadLabel: "Mac", summary: "ok") })

        let (host, clientSession, _) = try await connect(scope: .tabsOnly, relay)
        defer {
            Task {
                await host.close()
                await clientSession.close()
            }
        }
        let client = DeviceLinkClient(session: clientSession)

        let list = try await client.listChatSessions()
        #expect(list.deltaSyncVersion == 1)
        let listedRev = try #require(list.chats.first?.sessionRevision)

        // Full baseline fetch.
        let full = try await client.fetchChatSession(sessionID)
        let fullBytes = try DeviceLinkCodec.encode(full).count
        let baselineDigests = full.messageDigests()
        #expect(full.messages.count == 200)
        #expect(full.session.sessionRevision == listedRev)
        #expect(full.unchanged == nil)
        #expect(full.isIncremental == nil)

        // Unchanged check transfers zero transcript messages.
        let unchanged = try await client.fetchChatSession(sessionID, sinceRevision: listedRev)
        let unchangedBytes = try DeviceLinkCodec.encode(unchanged).count
        #expect(unchanged.unchanged == true)
        #expect(unchanged.messages.isEmpty)
        #expect(unchangedBytes < 1_000)

        // Mutate the last reply and drop the oldest prompt/reply pair.
        let removedIDs = Array(full.messages.prefix(2).map(\.id))
        let updatedLastID = full.messages[199].id
        let updatedReply = RemoteChatMessage(
            id: updatedLastID, role: "assistant",
            text: String(repeating: "Updated final reply. ", count: 120),
            timestamp: baseDate.addingTimeInterval(1_000))
        storeBox.mutate { current in
            current.removeFirst(2)
            current[current.count - 1] = updatedReply
        }

        let delta = try await client.fetchChatSession(
            sessionID, sinceRevision: listedRev, knownMessageDigests: baselineDigests)
        let deltaBytes = try DeviceLinkCodec.encode(delta).count
        #expect(delta.isIncremental == true)
        #expect(delta.messages == [updatedReply])
        #expect(delta.removedMessageIDs == removedIDs)
        #expect(deltaBytes < fullBytes / 20)

        // Backward compatibility: older host ignoring optional request fields still serves full detail.
        let legacyRelay = AgentRelayCapability(
            onFetchChatSession: { id in
                id == sessionID ? RemoteChatSessionDetail(session: full.session, messages: storeBox.value) : nil
            },
            onRunRemoteAsk: { _, _ in RemoteAskResponse(accepted: true, threadLabel: "Mac", summary: "ok") })
        let (legacyHost, legacyClientSession, _) = try await connect(scope: .tabsOnly, legacyRelay)
        defer {
            Task {
                await legacyHost.close()
                await legacyClientSession.close()
            }
        }
        let legacyClient = DeviceLinkClient(session: legacyClientSession)
        let legacyDetail = try await legacyClient.fetchChatSession(
            sessionID, sinceRevision: listedRev, knownMessageDigests: baselineDigests)
        #expect(legacyDetail.unchanged == nil)
        #expect(legacyDetail.isIncremental == nil)
        #expect(legacyDetail.messages.count == 198)
    }
}

private actor TestApprovalHost {
    private let ledger: RemoteApprovalLedger
    private var activeTurns: [UUID: UUID] = [:]
    private(set) var clearCounts: [UUID: Int] = [:]
    private(set) var emittedApprovalIDs: [UUID] = []

    init(timeout: Duration = .milliseconds(120)) {
        self.ledger = RemoteApprovalLedger(timeout: timeout)
    }

    func setActiveTurn(_ turnID: UUID?, for sessionID: UUID) {
        activeTurns[sessionID] = turnID
    }

    func isPending(_ approvalID: UUID) -> Bool {
        ledger.isPending(approvalID)
    }

    func clearCount(for messageID: UUID) -> Int {
        clearCounts[messageID, default: 0]
    }

    func request(
        approvalID: UUID,
        sessionID: UUID,
        turnID: UUID,
        messageID: UUID,
        onRegistered: @Sendable () -> Void = {}
    ) async -> Bool {
        guard !Task.isCancelled, activeTurns[sessionID] == turnID else { return false }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled, self.activeTurns[sessionID] == turnID else {
                    continuation.resume(returning: false)
                    return
                }
                self.ledger.register(
                    approvalID: approvalID,
                    sessionID: sessionID,
                    turnID: turnID,
                    messageID: messageID,
                    continuation: continuation,
                    onTimeout: { [weak self] id in
                        await self?.cancel(approvalID: id)
                    }
                )
                onRegistered()
                Task { [weak self] in
                    await self?.emitIfPending(approvalID: approvalID, sessionID: sessionID, turnID: turnID)
                }
            }
        } onCancel: {
            Task { [weak self] in
                await self?.cancel(approvalID: approvalID)
            }
        }
    }

    func emitIfPending(approvalID: UUID, sessionID: UUID, turnID: UUID) {
        guard ledger.isPending(approvalID), activeTurns[sessionID] == turnID else { return }
        emittedApprovalIDs.append(approvalID)
    }

    func resolve(approvalID: UUID, approved: Bool) -> (answered: Bool, sessionID: UUID, messageID: UUID)? {
        guard
            let result = ledger.resolve(
                approvalID: approvalID,
                approved: approved,
                isTurnActive: { sid, tid in self.activeTurns[sid] == tid }
            )
        else { return nil }
        clearCounts[result.messageID, default: 0] += 1
        return result
    }

    @discardableResult
    func cancel(approvalID: UUID) -> (sessionID: UUID, messageID: UUID)? {
        guard let cleared = ledger.cancel(approvalID: approvalID) else { return nil }
        clearCounts[cleared.messageID, default: 0] += 1
        return cleared
    }

    func denyAndCheckEmitSkipped(sessionID: UUID, turnID: UUID?, approvalID: UUID) -> Bool {
        let countBefore = emittedApprovalIDs.count
        for cleared in ledger.denyAll(sessionID: sessionID, turnID: turnID) {
            clearCounts[cleared.messageID, default: 0] += 1
        }
        let stillPending = ledger.isPending(approvalID)
        emitIfPending(approvalID: approvalID, sessionID: sessionID, turnID: turnID ?? UUID())
        return !stillPending && emittedApprovalIDs.count == countBefore
    }
}

private actor SilentLinkPipe: LinkPipe {
    let routeKind: LinkRouteKind = .bonjourLAN
    private var closed = false
    private var waiter: CheckedContinuation<Data, Error>?

    func sendFrame(_ data: Data) async throws {
        if closed { throw DeviceLinkError.transportClosed }
    }

    func receiveFrame() async throws -> Data {
        if closed { throw DeviceLinkError.transportClosed }
        return try await withCheckedThrowingContinuation { cont in
            if closed {
                cont.resume(throwing: DeviceLinkError.transportClosed)
            } else {
                waiter = cont
            }
        }
    }

    func close() async {
        closed = true
        waiter?.resume(throwing: DeviceLinkError.transportClosed)
        waiter = nil
    }
}

private actor FaultInjectingLinkPipe: LinkPipe {
    let routeKind: LinkRouteKind
    let maxFrameBytes: Int
    private let wrapped: any LinkPipe
    private var nextSendError: DeviceLinkError?
    private(set) var sendAttempts = 0

    init(wrapping wrapped: any LinkPipe, maxFrameBytes: Int = 4 * 1024 * 1024) {
        self.routeKind = wrapped.routeKind
        self.maxFrameBytes = maxFrameBytes
        self.wrapped = wrapped
    }

    func setNextSendError(_ error: DeviceLinkError?) {
        nextSendError = error
    }

    func sendFrame(_ data: Data) async throws {
        sendAttempts += 1
        if let error = nextSendError {
            nextSendError = nil
            throw error
        }
        try await wrapped.sendFrame(data)
    }

    func receiveFrame() async throws -> Data {
        try await wrapped.receiveFrame()
    }

    func close() async {
        await wrapped.close()
    }
}

final class InMemoryListenerTransport: LinkListenerTransport, @unchecked Sendable {
    let supportedKinds: Set<LinkRouteKind> = [.bonjourLAN]
    private let lock = NSLock()
    private var continuation: AsyncThrowingStream<any LinkPipe, Error>.Continuation?
    var acceptsDials = false

    func listen(serviceName: String, deviceKind: DeviceKind, fingerprintPrefix: String) -> AsyncThrowingStream<
        any LinkPipe, Error
    > {
        AsyncThrowingStream { cont in
            lock.withLock { continuation = cont }
        }
    }

    func yield(_ pipe: any LinkPipe) {
        let cont = lock.withLock { continuation }
        cont?.yield(pipe)
    }

    func dial(_ route: LinkRoute) async throws -> any LinkPipe {
        guard acceptsDials else { throw DeviceLinkError.transportClosed }
        let (client, server) = await InMemoryLinkPipe.makePair()
        yield(server)
        return client
    }

    func stopListening() async {
        let cont = lock.withLock { () -> AsyncThrowingStream<any LinkPipe, Error>.Continuation? in
            let current = continuation
            continuation = nil
            return current
        }
        cont?.finish()
    }
}

/// Minimal lock-guarded box so `@Sendable` handlers can record calls for assertions.
final class LockedBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.withLock { stored } }
    func mutate(_ body: (inout Value) -> Void) { lock.withLock { body(&stored) } }
}
