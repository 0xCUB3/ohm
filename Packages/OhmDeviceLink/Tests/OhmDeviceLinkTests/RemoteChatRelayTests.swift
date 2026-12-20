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

        let relay = AgentRelayCapability(
            onFetchProviderSettings: { forceRefresh in service.snapshot(forceRefresh: forceRefresh) },
            onUpdateProviderSettings: { patch, _ in service.apply(patch) },
            onRunRemoteAsk: { _, _ in RemoteAskResponse(accepted: true, threadLabel: "Mac", summary: "") }
        )

        let (host, clientSession, _) = try await connect(scope: .tabsOnly, relay)
        let client = DeviceLinkClient(session: clientSession)

        // `.tabsOnly` peers can inspect provider status, but cannot mutate settings.
        // Only installed providers appear by default (not a wall of uninstalled catalog rows).
        let initial = try await client.fetchProviderSettings()
        #expect(initial.providers.map(\.id) == ["codex", "claude"])
        #expect(initial.catalog.map(\.id) == LocalProviderSettingsService.catalogProviderIDs)
        let codexInitial = try #require(initial.providers.first(where: { $0.id == "codex" }))
        #expect(codexInitial.isInstalled && codexInitial.isEnabled)
        #expect(codexInitial.version == "v0.179.0")
        #expect(codexInitial.compactStatusLine == "Authenticated · ChatGPT")

        await #expect(throws: (any Error).self) {
            try await client.updateProviderSettings(RemoteProviderSettingsPatch(providerID: "codex", isEnabled: false))
        }

        // `.approve` peers can toggle providers, add catalog/custom ACP instances, rename, and remove them.
        await host.updateScope(.approve, hostTrustDial: .ask)
        let disabled = try await client.updateProviderSettings(
            RemoteProviderSettingsPatch(
                providerID: "codex",
                isEnabled: false,
                displayNameOverride: "Codex Work",
                customBinaryPath: "/opt/custom/codex"
            )
        )
        let codexDisabled = try #require(disabled.providers.first(where: { $0.id == "codex" }))
        #expect(!codexDisabled.isEnabled)
        #expect(codexDisabled.title == "Codex Work")
        #expect(codexDisabled.compactStatusLine == "Disabled")
        #expect(codexDisabled.customBinaryPath == "/opt/custom/codex")
        #expect(service.enabledHarnesses().map(\.providerID) == ["claude"])

        // Adding a catalog provider (Pi) surfaces it cleanly in the visible list as Not installed until configured.
        let withPi = try await client.updateProviderSettings(
            RemoteProviderSettingsPatch(addProviderKindID: "pi")
        )
        let pi = try #require(withPi.providers.first(where: { $0.id == "pi" }))
        #expect(!pi.isInstalled)
        #expect(pi.isRemovable)
        #expect(pi.compactStatusLine == "Not installed")

        // Adding a Custom ACP provider persists display name, binary path, and args, and can be removed cleanly.
        let withCustom = try await client.updateProviderSettings(
            RemoteProviderSettingsPatch(
                displayNameOverride: "My Local ACP",
                customBinaryPath: "/bin/sh",
                customArguments: ["acp", "--stdio"],
                addProviderKindID: "custom"
            )
        )
        let custom = try #require(withCustom.providers.first(where: { $0.baseKindID == "custom" }))
        #expect(custom.title == "My Local ACP")
        #expect(custom.isInstalled)
        #expect(custom.customArguments == ["acp", "--stdio"])
        #expect(custom.isRemovable)

        let afterRemove = try await client.updateProviderSettings(
            RemoteProviderSettingsPatch(providerID: custom.id, removeProvider: true)
        )
        #expect(!afterRemove.providers.contains(where: { $0.id == custom.id }))

        // Re-reading from a fresh service instance confirms persistence on disk.
        let reloaded = LocalProviderSettingsService(storageURL: tempDir.appendingPathComponent("providers.json"))
        #expect(reloaded.loadConfig().providers["codex"]?.isEnabled == false)
        #expect(reloaded.loadConfig().providers["codex"]?.displayNameOverride == "Codex Work")
        #expect(reloaded.loadConfig().providers["codex"]?.customBinaryPath == "/opt/custom/codex")

        // Reset clears display name, custom binary path, and model overrides.
        let reset = try await client.updateProviderSettings(
            RemoteProviderSettingsPatch(providerID: "codex", isEnabled: true, resetProvider: true)
        )
        let codexReset = try #require(reset.providers.first(where: { $0.id == "codex" }))
        #expect(codexReset.isEnabled)
        #expect(codexReset.title == "Codex")
        #expect(codexReset.customBinaryPath == nil)

        await clientSession.close()
        await host.close()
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

    @Test("AgentStreamTurnFilter ignores delayed old-turn completions and duplicate sequences after steer")
    func turnFilterIgnoresDelayedCompletionAfterSteer() {
        let sessionID = UUID()
        var filter = AgentStreamTurnFilter(activeTurnID: "turn-1")

        let accepted1 = filter.accepts(
            RemoteAgentStreamFrame(sessionID: sessionID, turnID: "turn-1", sequence: 1, event: .textDelta("a")))
        #expect(accepted1)
        let acceptedDup = filter.accepts(
            RemoteAgentStreamFrame(sessionID: sessionID, turnID: "turn-1", sequence: 1, event: .textDelta("dup")))
        #expect(!acceptedDup)

        // Steer to turn-2.
        filter.reset(to: "turn-2")
        let acceptedStale = filter.accepts(
            RemoteAgentStreamFrame(
                sessionID: sessionID, turnID: "turn-1", sequence: 99, event: .completed(finalText: "stale")))
        #expect(!acceptedStale)
        let acceptedNew1 = filter.accepts(
            RemoteAgentStreamFrame(sessionID: sessionID, turnID: "turn-2", sequence: 1, event: .textDelta("new")))
        #expect(acceptedNew1)
        let acceptedNew2 = filter.accepts(
            RemoteAgentStreamFrame(
                sessionID: sessionID, turnID: "turn-2", sequence: 2, event: .completed(finalText: "done")))
        #expect(acceptedNew2)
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

    @Test("DeviceLinkHostServer.updateAllTrustDials downgrades scope and revokes removed peers live")
    func hostServerLiveDowngradeAndRevocation() async throws {
        let hostIdentity = DeviceIdentity(name: "Mac mini", kind: .macDesktop)
        let peerIdentity = DeviceIdentity(name: "MacBook Pro", kind: .macBook)
        let paired = LockedBox<[String: LinkedDevice]>([
            peerIdentity.fingerprint: LinkedDevice(
                id: peerIdentity.deviceID,
                name: peerIdentity.name,
                kind: peerIdentity.kind,
                publicKeyFingerprint: peerIdentity.fingerprint,
                publicKeyData: peerIdentity.publicKeyData,
                grantedScope: .approve,
                routes: []
            )
        ])
        let listener = InMemoryListenerTransport()
        let server = DeviceLinkHostServer(
            identity: hostIdentity,
            transport: listener,
            lookupPeer: { fp in paired.value[fp] },
            lookupTrustDial: { .ask },
            onPeerPaired: { _ in }
        )
        let receivedTurnIDs = LockedBox<[String?]>([])
        await server.register(
            AgentRelayCapability(
                onListChatSessions: { [] },
                onSendChatMessage: { req, _ in
                    receivedTurnIDs.mutate { $0.append(req.turnID) }
                    return RemoteChatSessionDetail(
                        session: RemoteChatSessionSummary(
                            id: req.sessionID ?? UUID(), title: "t", spaceName: "Headless", preview: ""),
                        messages: []
                    )
                },
                onRunRemoteAsk: { _, _ in RemoteAskResponse(accepted: false, threadLabel: "", summary: "") }
            )
        )
        await server.startHosting()

        let (clientPipe, serverPipe) = await InMemoryLinkPipe.makePair()
        listener.yield(serverPipe)
        let channel = try await SecureChannel.establish(
            over: clientPipe,
            localIdentity: peerIdentity,
            isInitiator: true,
            expectedPeerFingerprint: hostIdentity.fingerprint
        )
        let clientSession = LinkSession(channel: channel, grantedScope: .approve)
        await clientSession.start()
        let client = DeviceLinkClient(session: clientSession)

        for _ in 0..<50 {
            if await server.connectedPeerCount == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await server.connectedPeerCount == 1)

        // With .approve, sendChatMessage succeeds and preserves turnID across the encrypted wire.
        let sessionID = UUID()
        _ = try await client.sendChatMessage(
            RemoteChatSendRequest(sessionID: sessionID, prompt: "first", turnID: "turn-1"))
        #expect(receivedTurnIDs.value == ["turn-1"])

        // Live downgrade to .tabsOnly takes effect on the active session immediately.
        paired.mutate { map in
            guard let existing = map[peerIdentity.fingerprint] else { return }
            map[peerIdentity.fingerprint] = LinkedDevice(
                id: existing.id,
                name: existing.name,
                kind: existing.kind,
                publicKeyFingerprint: existing.publicKeyFingerprint,
                publicKeyData: existing.publicKeyData,
                grantedScope: .tabsOnly,
                routes: existing.routes
            )
        }
        await server.updateAllTrustDials(.ask)
        #expect(try await client.listChatSessions().isEmpty)
        await #expect(throws: (any Error).self) {
            try await client.sendChatMessage(
                RemoteChatSendRequest(sessionID: sessionID, prompt: "blocked", turnID: "turn-2"))
        }
        #expect(receivedTurnIDs.value == ["turn-1"])

        // Live removal from the paired archive revokes and closes the active session immediately.
        paired.mutate { $0.removeAll() }
        await server.updateAllTrustDials(.ask)
        #expect(await server.connectedPeerCount == 0)
        await #expect(throws: (any Error).self) {
            try await client.listChatSessions()
        }

        await clientSession.close()
        await server.stopHosting()
    }
}

private final class InMemoryListenerTransport: LinkListenerTransport, @unchecked Sendable {
    let supportedKinds: Set<LinkRouteKind> = [.bonjourLAN]
    private let lock = NSLock()
    private var continuation: AsyncThrowingStream<any LinkPipe, Error>.Continuation?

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
        throw DeviceLinkError.transportClosed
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
private final class LockedBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.withLock { stored } }
    func mutate(_ body: (inout Value) -> Void) { lock.withLock { body(&stored) } }
}
