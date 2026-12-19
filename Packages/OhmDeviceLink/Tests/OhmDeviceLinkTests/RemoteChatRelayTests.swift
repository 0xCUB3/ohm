import Foundation
import OhmCore
import OhmDeviceLink
import OhmDeviceLinkHost
import Testing

@Suite("Agent Relay remote chat sessions")
struct RemoteChatRelayTests {
    /// Encrypted host/client session pair over an in-memory pipe, with `capability` registered on the host.
    private func connect(
        scope: DeviceLinkScope,
        trustDial: TrustDialMode = .handsFree,
        _ capability: AgentRelayCapability
    ) async throws -> (host: LinkSession, clientSession: LinkSession, serverPipe: InMemoryLinkPipe) {
        let (cPipe, sPipe) = await InMemoryLinkPipe.makePair()
        async let sChTask = SecureChannel.establish(
            over: sPipe, localIdentity: DeviceIdentity(name: "Mac mini", kind: .macDesktop), isInitiator: false)
        async let cChTask = SecureChannel.establish(
            over: cPipe, localIdentity: DeviceIdentity(name: "iPhone", kind: .iPhone), isInitiator: true)
        let (sCh, cCh) = try await (sChTask, cChTask)
        let host = LinkSession(channel: sCh, grantedScope: scope, hostTrustDial: trustDial)
        let clientSession = LinkSession(channel: cCh, grantedScope: scope, hostTrustDial: trustDial)
        await host.register(capability)
        await host.start()
        await clientSession.start()
        return (host, clientSession, sPipe)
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
            onListChatSessions: { [summary] },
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
            onStopChatSession: { id, _ in
                stopped.mutate { $0.append(id) }
                return id == sessionID
            },
            onRunRemoteAsk: { _, _ in RemoteAskResponse(accepted: true, threadLabel: "Mac", summary: "ok") }
        )
        let (host, clientSession, _) = try await connect(scope: .approve, relay)
        let client = DeviceLinkClient(session: clientSession)

        #expect(try await client.listChatSessions() == [summary])
        let detail = try await client.fetchChatSession(sessionID)
        #expect(detail.session == summary && detail.messages.map(\.text) == ["hi"])
        await #expect(throws: (any Error).self) { try await client.fetchChatSession(UUID()) }

        let req = RemoteChatSendRequest(
            sessionID: sessionID, prompt: "Summarize", steer: true, activeTabURL: "https://stripe.com",
            activeTabTitle: "Stripe", clearWorkspace: true)
        let reply = try await client.sendChatMessage(req)
        #expect(reply.messages.first?.text == "iPhone: Summarize")
        #expect(reply.messages.last?.isStreaming == true)
        #expect(sent.value == [req])
        #expect(sent.value.first?.clearWorkspace == true)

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
            onListChatSessions: { [] },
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

    @Test("Tabs Only can list and read chats but cannot send, stop, or run; Approve can send and stop")
    func scopeGating() async throws {
        let calls = LockedBox(0)
        let relay = AgentRelayCapability(
            onListChatSessions: { [] },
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
            onStopChatSession: { _, _ in
                calls.mutate { $0 += 1 }
                return true
            },
            onRunRemoteAsk: { _, _ in RemoteAskResponse(accepted: true, threadLabel: "Mac", summary: "ok") }
        )
        let (host, clientSession, _) = try await connect(scope: .tabsOnly, relay)
        let client = DeviceLinkClient(session: clientSession)

        #expect(try await client.listChatSessions().isEmpty)
        _ = try await client.fetchChatSession(UUID())
        await #expect(throws: (any Error).self) {
            try await client.sendChatMessage(RemoteChatSendRequest(prompt: "hi"))
        }
        await #expect(throws: (any Error).self) { try await client.stopChatSession(UUID()) }
        #expect(calls.value == 0)

        // Approve (the iPhone/iPad pairing default) on an Ask-mode host can chat and stop, but not one-shot run.
        await host.updateScope(.approve, hostTrustDial: .ask)
        _ = try await client.sendChatMessage(RemoteChatSendRequest(prompt: "hi"))
        #expect(try await client.stopChatSession(UUID()))
        #expect(calls.value == 2)
        await #expect(throws: (any Error).self) { try await client.runRemoteAsk(RemoteAskRequest(prompt: "go")) }

        await clientSession.close()
        await host.close()
    }

    @Test("Private and locked Space chats never cross LinkChatView or the encrypted wire")
    @MainActor
    func privateSpaceChatCanary() async throws {
        let store = BrowserStore.sample(includeSampleRemoteDevices: false)
        let work = try #require(store.spaces.first { $0.kind != .private && !$0.isLocked })
        let privateSpace = try #require(store.spaces.first { $0.kind == .private })
        let canary = "PRIVATE_CHAT_CANARY_424242"
        let workThread = RemoteChatThreadRef(
            id: UUID(),
            spaceID: work.id,
            title: "Release notes",
            updatedAt: Date(timeIntervalSince1970: 100),
            workspaceName: "wBlock",
            workspacePath: "/Users/test/projects/wBlock"
        )
        let privateThread = RemoteChatThreadRef(
            id: UUID(),
            spaceID: privateSpace.id,
            title: canary,
            updatedAt: Date(),
            workspaceName: canary,
            workspacePath: "/tmp/\(canary)"
        )
        let streamingID = UUID()
        store.askMessages.append(
            AskMessage(role: .user, text: "Draft  the\nnotes", spaceID: work.id, threadID: workThread.id))
        store.askMessages.append(
            AskMessage(
                id: streamingID, role: .assistant, text: "", isStreaming: true, spaceID: work.id,
                threadID: workThread.id,
                route: AskRouteStamp(source: .model, engine: .claudeCode, agentName: "Claude Code", modelName: "Sonnet")
            ))
        store.askMessages.append(
            AskMessage(role: .user, text: canary, spaceID: privateSpace.id, threadID: privateThread.id))

        // New remote chats never default into Private, even while Private is active.
        store.selectSpace(privateSpace.id)
        let view = LinkChatView(store: store)
        #expect(view.defaultSpaceID().flatMap { store.space($0)?.kind } != .private)
        #expect(view.detail(thread: privateThread) == nil)

        let threads = [privateThread, workThread]
        let live = [streamingID: "Here are the notes"]
        let relay = AgentRelayCapability(
            onListChatSessions: {
                await MainActor.run { LinkChatView(store: store).summaries(threads: threads, liveText: live) }
            },
            onFetchChatSession: { id in
                await MainActor.run {
                    threads.first { $0.id == id }.flatMap {
                        LinkChatView(store: store).detail(thread: $0, liveText: live)
                    }
                }
            },
            onRunRemoteAsk: { _, _ in RemoteAskResponse(accepted: false, threadLabel: "Mac", summary: "") }
        )
        let (host, clientSession, serverPipe) = try await connect(scope: .tabsOnly, relay)
        let client = DeviceLinkClient(session: clientSession)

        let sessions = try await client.listChatSessions()
        #expect(sessions.map(\.id) == [workThread.id])
        let summary = try #require(sessions.first)
        #expect(summary.isRunning && summary.messageCount == 2 && summary.spaceName == work.name)
        #expect(summary.preview == "Here are the notes")
        #expect(summary.modelLabel?.contains("Sonnet") == true)
        #expect(summary.workspaceName == "wBlock")
        #expect(summary.workspacePath == "/Users/test/projects/wBlock")

        let detail = try await client.fetchChatSession(workThread.id)
        #expect(detail.messages.map(\.role) == ["user", "assistant"])
        #expect(detail.messages.last?.isStreaming == true)
        await #expect(throws: (any Error).self) { try await client.fetchChatSession(privateThread.id) }

        let canaryBytes = Data(canary.utf8)
        for frame in await serverPipe.recordedOutgoingCiphertext {
            #expect(frame.range(of: canaryBytes) == nil)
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
        let stream = await client.subscribeAgentEvents(sessionID: sessionID)

        let collector = Task<[RemoteAgentStreamEvent], Never> {
            var received: [RemoteAgentStreamEvent] = []
            for await item in stream {
                received.append(item.event)
                if case .completed = item.event { break }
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
}

/// Minimal lock-guarded box so `@Sendable` handlers can record calls for assertions.
private final class LockedBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.withLock { stored } }
    func mutate(_ body: (inout Value) -> Void) { lock.withLock { body(&stored) } }
}
