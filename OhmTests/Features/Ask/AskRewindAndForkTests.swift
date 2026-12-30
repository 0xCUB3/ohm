import OhmAgentRuntime
import OhmCore
import OhmDeviceLink
import XCTest

@testable import Ohm

/// Says whether its session can be gone on with only once it is let.
private final class HeldTransport: HarnessTransport {
    let kind = HarnessKind.claudeCode
    var lastSessionID: String? { get async { "session" } }
    private let asked = AsyncStream.makeStream(of: Void.self)
    private let answered = AsyncStream.makeStream(of: Void.self)

    func canResumeSession(sessionID _: UUID) async -> Bool {
        asked.continuation.finish()
        for await _ in answered.stream {}
        return true
    }

    func waitUntilAsked() async { for await _ in asked.stream {} }
    func answer() { answered.continuation.finish() }
    func start(request _: HarnessRequest) async -> AsyncStream<HarnessEvent> { AsyncStream { $0.finish() } }
    func stop() async {}
}

/// Going back to an earlier message of a chat, and going on from one in a chat of its own.
@MainActor
final class AskRewindAndForkTests: XCTestCase {
    // MARK: - Variables

    private let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    // MARK: - Actions - Setup

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeStore(
        local: TestBrowserAskBackend? = nil, remote: TestBrowserAskBackend = TestBrowserAskBackend(),
        macs: [UUID] = []
    ) -> AskSessionStore {
        let bridge = OhmDeviceLinkBridge(archive: .init(url: dir.appending(path: "paired.json")))
        for id in macs {
            let identity = DeviceIdentity(name: "Mini", kind: .macDesktop)
            bridge.remember(
                LinkedDevice(
                    id: id, name: identity.name, kind: identity.kind, publicKeyFingerprint: identity.fingerprint,
                    publicKeyData: identity.publicKeyData, grantedScope: .approve))
        }
        let store = AskSessionStore(
            local: local, remote: remote, deviceLink: DeviceLinkSessionStore(bridge: bridge, hosting: nil),
            archive: OhmLocalArchive(url: dir.appending(path: "threads.json")))
        store.isSpaceLocked = { _ in false }
        return store
    }

    private func makeBackend() -> TestBrowserAskBackend {
        let model = BrowserAskModel(id: "sonnet", title: "Sonnet", efforts: [], defaultEffortID: "", isDefault: true)
        return TestBrowserAskBackend(
            providers: [
                BrowserAskProvider(id: "claude", title: "Claude", symbol: "sparkles", models: [model], isReady: true)
            ], takesAnswers: true)
    }

    private func turn(_ prompt: String, at time: TimeInterval, attachments: [BrowserAskAttachment] = [])
        -> BrowserAskTurn
    {
        BrowserAskTurn(
            id: UUID(), prompt: prompt, reply: "Re: \(prompt)", state: .done,
            startedAt: Date(timeIntervalSinceReferenceDate: time), attachments: attachments)
    }

    private func say(
        _ prompt: String, in id: UUID, on store: AskSessionStore, via backend: TestBrowserAskBackend,
        events: [BrowserAskEvent] = []
    ) async {
        XCTAssertTrue(store.send(prompt, in: id))
        await backend.waitForRun()
        for event in events { backend.emit(event) }
        backend.emit(.completed("Re: \(prompt)"))
        backend.finishStream()
        while store.thread(id)?.isRunning == true || !store.running.isEmpty { await Task.yield() }
    }

    private func roundTrip(_ thread: BrowserAskThread) throws -> BrowserAskThread {
        try JSONDecoder().decode(BrowserAskThread.self, from: JSONEncoder().encode(thread))
    }

    // MARK: - Actions - Rewinding

    func testARewindStartsTheAgentOverAndAnUndoBringsAllOfItBack() async throws {
        let backend = makeBackend()
        let store = makeStore(local: backend)
        await store.refreshProviders()
        let chat = store.startThread(in: UUID())
        await say("One", in: chat.id, on: store, via: backend)
        let work = AgentStepWork(command: "ls")
        await say(
            "Two", in: chat.id, on: store, via: backend,
            events: [
                .stepStarted(id: "s", toolName: "Bash"), .stepWork(id: "s", work),
                .stepFinished(id: "s", isError: false),
            ])
        await say("Three", in: chat.id, on: store, via: backend)
        let before = try XCTUnwrap(store.thread(chat.id)?.turns)
        let file = BrowserAskAttachment(fileURL: dir.appending(path: "notes.txt"))
        store.update(chat.id) { $0.turns[1].attachments = [file] }
        store.setDraft("Half a thought", for: chat.id)

        let backup = try XCTUnwrap(store.rewind(chat.id, before: before[1].id))
        XCTAssertEqual(store.thread(chat.id)?.turns.map(\.prompt), ["One"])
        XCTAssertEqual(store.thread(chat.id)?.rewoundTurnIDs, before[1...].map(\.id))
        XCTAssertEqual(store.draft(for: chat.id), "Two")
        XCTAssertEqual(store.attachments(for: chat.id), [file])
        XCTAssertEqual(backend.resetThreadIDs, [chat.id])
        XCTAssertTrue(backend.forgottenThreadIDs.isEmpty, "The chat keeps its tabs and devices.")

        // Another chat that goes meanwhile doesn't take along what an Undo needs.
        let fork = try XCTUnwrap(store.forkThread(chat.id))
        store.deleteThread(fork.id)
        XCTAssertTrue(store.undoRewind(backup, in: chat.id))
        let restored = try XCTUnwrap(store.thread(chat.id))
        XCTAssertEqual(restored.turns.map(\.id), before.map(\.id))
        XCTAssertTrue(restored.rewoundTurnIDs.isEmpty)
        XCTAssertEqual(store.draft(for: chat.id), "Half a thought")
        XCTAssertTrue(store.attachments(for: chat.id).isEmpty)
        XCTAssertEqual(backend.resetThreadIDs, [chat.id, chat.id])
        let step = try XCTUnwrap(restored.turns[1].steps.first)
        XCTAssertNotNil(step.workID)
        let kept = await store.work(of: step, in: chat.id)
        XCTAssertEqual(kept?.command, "ls")
        XCTAssertFalse(store.undoRewind(backup, in: chat.id), "It is undone once.")

        // A message sent instead goes on from what was left, and there is no way back from it.
        let again = try XCTUnwrap(store.rewind(chat.id, before: before[1].id))
        await say("Two, better", in: chat.id, on: store, via: backend)
        XCTAssertEqual(backend.requests.last?.priorTurns.map(\.id), [before[0].id])
        XCTAssertFalse(store.undoRewind(again, in: chat.id))
        XCTAssertEqual(store.thread(chat.id)?.turns.map(\.prompt), ["One", "Two, better"])
        XCTAssertNil(store.pendingRewinds[chat.id])
    }

    func testARewindLeavesARunningAPrivateAndAnotherMacsChatAsTheyAre() async throws {
        let backend = makeBackend()
        let (home, hidden, mac) = (UUID(), UUID(), UUID())
        let store = makeStore(local: backend, macs: [mac])
        await store.refreshProviders()
        store.isPrivateSpace = { $0 == hidden }
        let wake = AskWakeNotification(source: .system, outcome: "done", summary: "Done", taskIDs: [])
        var woken = turn("Woke", at: 2)
        woken.wakeNotification = wake
        func chat(in space: UUID, on host: UUID? = nil) -> BrowserAskThread {
            let chat = store.startThread(in: space, on: host)
            store.update(chat.id) { $0.turns = [turn("One", at: 1), woken] }
            return store.thread(chat.id)!
        }
        for chat in [chat(in: hidden), chat(in: home, on: mac)] {
            XCTAssertFalse(store.offersRewind(in: chat))
            XCTAssertNil(store.rewind(chat.id, before: chat.turns[0].id))
            XCTAssertEqual(store.thread(chat.id)?.turns.count, 2)
        }
        let own = chat(in: home)
        XCTAssertNil(store.rewind(own.id, before: woken.id), "Nobody wrote what woke the chat.")
        XCTAssertNil(store.rewind(own.id, before: UUID()))
        store.send("Go on", in: own.id)
        await backend.waitForRun()
        XCTAssertNil(store.rewind(own.id, before: own.turns[0].id))
        XCTAssertEqual(store.thread(own.id)?.turns.count, 3)
        store.stop(own.id)
    }

    func testARewindAndItsUndoStayBehindALockAndInThePlaceTheyWereMade() async throws {
        let (home, other, mac) = (UUID(), UUID(), UUID())
        let store = makeStore(local: makeBackend(), macs: [mac])
        var locked: Set<UUID> = []
        store.isSpaceLocked = { locked.contains($0) }
        var bank = turn("Balance?", at: 1)
        bank.spaceID = other
        func chat(_ turns: [BrowserAskTurn]) -> BrowserAskThread {
            let chat = store.startThread(in: home)
            store.update(chat.id) { $0.turns = turns }
            return store.thread(chat.id)!
        }
        let kept = chat([turn("Hi", at: 0), bank])
        locked = [other]
        let count = store.threads.count
        XCTAssertNil(store.rewind(kept.id, before: bank.id), "It would show the rest of a locked chat.")
        XCTAssertNil(store.forkThread(kept.id, upToTurnID: kept.turns[0].id))
        XCTAssertEqual(store.thread(kept.id)?.turns.count, 2)
        XCTAssertEqual(store.threads.count, count)

        // What was cut comes back neither into a locked Space's reach nor to where the chat went since.
        locked = []
        let backup = try XCTUnwrap(store.rewind(kept.id, before: bank.id))
        locked = [other]
        XCTAssertFalse(store.undoRewind(backup, in: kept.id))
        locked = []
        XCTAssertTrue(store.undoRewind(backup, in: kept.id))

        let changes: [(UUID) -> Void] = [
            { store.setHost(mac, for: $0) }, { store.setWorkspace("/tmp/elsewhere", for: $0) },
            { store.place($0, in: UUID()) },
        ]
        for change in changes {
            let chat = chat([turn("One", at: 1)])
            let backup = try XCTUnwrap(store.rewind(chat.id, before: chat.turns[0].id))
            change(chat.id)
            XCTAssertFalse(store.undoRewind(backup, in: chat.id))
            XCTAssertEqual(store.thread(chat.id)?.turns, [])
        }

        let long = chat((0..<600).map { turn("\($0)", at: TimeInterval($0)) })
        store.rewind(long.id, before: long.turns[0].id)
        XCTAssertEqual(store.thread(long.id)?.rewoundTurnIDs, long.turns.map(\.id))
    }

    /// The turn it was saving for ended before the reset, and its transport answers only after.
    func testASessionLetGoOfIsNotSavedAgain() async throws {
        let app = try BrowserMacApplication()
        let memory = try XCTUnwrap(app.ohm.activate().ask.memoryLearner)
        let backend = OhmMacAskBackend(
            browser: OhmOhmBrowserBridge(application: app), memory: memory,
            sessionArchive: OhmLocalArchive(url: dir.appending(path: "sessions.json")))
        let harness = DiscoveredHarness(name: "claude", executablePath: "/x/claude", authStatus: .authenticated)
        let (id, session) = (UUID(), UUID())
        func entry(_ transport: HeldTransport, _ sessionID: UUID) -> OhmMacAskBackend.ThreadTransport {
            .init(
                providerID: "claude", sessionID: sessionID, fingerprint: harness.runtimeFingerprint(credentialEpoch: 0),
                spawnDirectoryPath: "/tmp", transport: transport, handoffDelivered: true)
        }
        func save(_ transport: HeldTransport, _ sessionID: UUID) async -> Bool {
            await backend.saveSession(
                for: id, providerID: "claude", spawnDirectoryPath: "/tmp", transport: transport, sessionID: sessionID,
                isPrivateSpace: false)
        }
        for replaces in [false, true] {
            let old = HeldTransport()
            backend.transports[id] = entry(old, session)
            let saving = Task { await save(old, session) }
            await old.waitUntilAsked()
            backend.resetSession(threadID: id)
            if replaces { backend.transports[id] = entry(HeldTransport(), UUID()) }
            old.answer()
            let isSaved = await saving.value
            XCTAssertFalse(isSaved)
            XCTAssertNil(backend.savedSessions[id])
        }
        let current = HeldTransport()
        backend.transports[id] = entry(current, session)
        let saving = Task { await save(current, session) }
        await current.waitUntilAsked()
        current.answer()
        let isSaved = await saving.value
        XCTAssertTrue(isSaved)
        backend.forget(threadID: id)
        XCTAssertNil(backend.savedSessions[id])
    }

    func testADeviceWithACopyOfAChatDropsTheTurnsItsMacRewound() async throws {
        let (mac, session) = (UUID(), UUID())
        let backend = TestBrowserAskBackend()
        var turns = [turn("One", at: 1), turn("Two", at: 2), turn("Three", at: 3)]
        for index in turns.indices { turns[index].remoteMessageID = turns[index].id }
        backend.turnsHandler = { _, _ in turns }
        let store = makeStore(remote: backend, macs: [mac])
        func sync(_ version: String, rewound: [UUID] = []) async {
            var chat = BrowserAskThread(id: session, title: "Trip", hostDeviceID: mac, remoteSessionID: session)
            chat.remoteVersion = version
            chat.rewoundTurnIDs = rewound
            backend.hosted[mac] = [.init(thread: chat)]
            await store.syncChats(with: mac)
            // One that isn't on screen takes its turns as it is opened.
            await store.loadTurns(of: session)
        }
        await sync("1")
        XCTAssertEqual(store.thread(session)?.turns.map(\.prompt), ["One", "Two", "Three"])
        let unsent = turn("Never reached the Mac", at: 4)
        store.update(session) { $0.turns.append(unsent) }

        let all = turns
        turns = [all[0]]
        await sync("2", rewound: all[1...].map(\.id) + [unsent.id])
        XCTAssertEqual(store.thread(session)?.turns.map(\.id), [all[0].id, unsent.id])

        // The Mac undid it, and later cut everything.
        turns = all
        await sync("3")
        XCTAssertEqual(store.thread(session)?.turns.map(\.id), all.map(\.id) + [unsent.id])
        turns = []
        await sync("4", rewound: all.map(\.id))
        XCTAssertEqual(store.thread(session)?.turns.map(\.id), [unsent.id])
    }

    // MARK: - Actions - Forking

    func testAForkMayDoNoMoreThanItsSourceAndLeadsBackToIt() async throws {
        let (home, hidden, mac, tab) = (UUID(), UUID(), UUID(), UUID())
        let store = makeStore(local: makeBackend(), macs: [mac])
        var locked: Set<UUID> = []
        store.isSpaceLocked = { locked.contains($0) }
        store.isPrivateSpace = { $0 == hidden }
        store.spaceIDForTab = { $0 == tab ? hidden : nil }
        let source = store.startThread(in: home)
        store.update(source.id) {
            $0.title = "Trip"
            $0.turns = [self.turn("One", at: 1)]
            $0.isFolderAgents = true
            $0.delegatedTrustCeiling = .look
            $0.delegatedDepth = 2
        }
        let fork = try roundTrip(try XCTUnwrap(store.forkThread(source.id)))
        XCTAssertTrue(fork.isFolderAgents)
        XCTAssertEqual(fork.delegatedTrustCeiling, .look)
        XCTAssertEqual(fork.delegatedDepth, 2)
        XCTAssertEqual(fork.forkedFromThreadID, source.id)
        XCTAssertEqual(fork.title, "Trip fork")
        XCTAssertTrue(fork.isListedChat)
        XCTAssertEqual(store.forkThread(fork.id)?.title, "Trip fork")
        XCTAssertEqual(store.forkThread(source.id, title: "Mine")?.title, "Mine")

        // It names its source only while that one may show.
        XCTAssertEqual(store.origin(of: fork)?.chat?.id, source.id)
        let other = UUID()
        store.update(source.id) { $0.spaceID = other }
        locked = [other]
        XCTAssertNil(try XCTUnwrap(store.origin(of: fork)).chat)
        XCTAssertNil(try XCTUnwrap(store.origin(of: fork)).title)
        locked = []
        store.deleteThread(source.id)
        let orphan = try XCTUnwrap(store.thread(fork.id))
        XCTAssertNil(try XCTUnwrap(store.origin(of: orphan)).chat)
        XCTAssertNil(try XCTUnwrap(store.origin(of: orphan)).title)

        // What only a tab kept private stays private without the tab.
        let bound = store.startThread(in: home)
        store.update(bound.id) {
            $0.turns = [self.turn("Balance?", at: 1)]
            $0.boundTabID = tab
        }
        XCTAssertTrue(store.touchesPrivateSpace(try XCTUnwrap(store.forkThread(bound.id))))

        // Another Mac doesn't say how far it lets a subagent go.
        let child = store.startThread(in: home, on: mac)
        store.update(child.id) {
            $0.turns = [self.turn("Audit", at: 1)]
            $0.parentThreadID = UUID()
        }
        XCTAssertEqual(store.forkThread(child.id)?.delegatedTrustCeiling, .look)
    }

    func testAForkOfAnotherMacsChatIsHeldToItsLimitsOnBothSides() async throws {
        let (mac, session) = (UUID(), UUID())
        let said = turn("One", at: 1)
        let remote = TestBrowserAskBackend()
        remote.turnsHandler = { _, _ in [said] }
        var chat = BrowserAskThread(id: session, title: "Audit", hostDeviceID: mac, remoteSessionID: session)
        chat.remoteVersion = "1"
        chat.delegatedTrustCeiling = .look
        chat.delegatedDepth = 2
        remote.hosted[mac] = [.init(thread: chat)]
        let store = makeStore(remote: remote, macs: [mac])
        await store.syncChats(with: mac)
        let fork = try XCTUnwrap(store.forkThread(session))
        let again = try XCTUnwrap(store.forkThread(fork.id))
        for fork in [fork, again] {
            XCTAssertEqual(fork.delegatedTrustCeiling, .look)
            XCTAssertEqual(fork.delegatedDepth, 2)
        }
        // The Mac never hears of the fork between them.
        store.deleteThread(fork.id)
        store.send("Go on", in: again.id)
        await remote.waitForRun()
        let sent = try XCTUnwrap(remote.requests.last)
        XCTAssertEqual(sent.trustDial, .look)
        XCTAssertEqual(sent.delegatedDepth, 2)
        XCTAssertEqual(sent.forkedFromSessionID, session)
        remote.emit(.acknowledged(sent.turnID))
        remote.complete(again.id)
        while store.thread(again.id)?.isRunning == true { await Task.yield() }
        XCTAssertEqual(store.thread(again.id)?.turns.last?.remoteMessageID, sent.turnID)

        // The Mac holds the fork to its own chat's limits, even for a device that says nothing of them.
        let host = makeStore(local: makeBackend())
        await host.refreshProviders()
        let source = host.startThread(in: UUID())
        host.update(source.id) {
            $0.title = "Audit"
            $0.turns = [self.turn("One", at: 1)]
            $0.delegatedTrustCeiling = .look
            $0.delegatedDepth = 2
        }
        let newID = UUID()
        let hosted = try XCTUnwrap(
            host.hostTurn(
                sessionID: newID, prompt: "Go on", steer: false, workspacePath: nil, clearWorkspace: false, page: nil,
                trustDial: .handsFree, forkedFrom: source.id))
        XCTAssertEqual(hosted.id, newID)
        XCTAssertEqual(hosted.title, "Audit fork")
        XCTAssertEqual(host.dial(of: hosted.id), .look)
        XCTAssertEqual(hosted.delegatedDepth, 2)
        XCTAssertEqual(hosted.forkedFromThreadID, source.id)
        host.stop(hosted.id)
    }

    func testTheForkCommandGoesOnFromTheLastReplyWhileItsChatRunsOn() async throws {
        XCTAssertEqual(AskForkCommand(" /fork  try\nthis ")?.words, "try\nthis")
        XCTAssertEqual(AskForkCommand("/fork")?.words, "")
        for message in ["/forked", "so /fork", "fork it", ""] { XCTAssertNil(AskForkCommand(message)) }

        let backend = makeBackend()
        let store = makeStore(local: backend)
        await store.refreshProviders()
        let spaceID = UUID()
        let chat = store.startThread(in: spaceID)
        XCTAssertNil(store.forkChat(chat.id), "Nothing was said yet.")
        await say("One", in: chat.id, on: store, via: backend)
        store.send("Two", in: chat.id)
        await backend.waitForRun()

        let fork = try XCTUnwrap(store.forkChat(chat.id, saying: "Or this?"))
        XCTAssertEqual(fork.turns.map(\.prompt), ["One", "Or this?"])
        XCTAssertEqual(store.current(in: spaceID)?.id, fork.id)
        XCTAssertEqual(store.thread(chat.id)?.turns.map(\.prompt), ["One", "Two"])
        XCTAssertTrue(store.thread(chat.id)?.isRunning == true)
        await backend.waitForRun()
        XCTAssertEqual(backend.requests.last?.threadID, fork.id)

        // Alone it sends nothing, and takes along what was attached.
        let file = BrowserAskAttachment(fileURL: dir.appending(path: "notes.txt"))
        store.setAttachments([file], for: chat.id)
        let units = ChatQuote.folded("Re: One")
        let first = try XCTUnwrap(store.thread(chat.id)?.turns.first)
        let quote = try XCTUnwrap(
            ChatQuote("Re: One", at: 0..<units.count, of: units, turnID: first.id, place: .reply, prompt: "One"))
        store.setQuotes([quote], for: chat.id)
        let sent = backend.requests.count
        let quiet = try XCTUnwrap(store.forkChat(chat.id))
        XCTAssertEqual(backend.requests.count, sent)
        XCTAssertEqual(quiet.turns.map(\.prompt), ["One"])
        XCTAssertEqual(store.attachments(for: quiet.id), [file])
        XCTAssertEqual(store.quotes(for: quiet.id).map(\.turnID), [quiet.turns[0].id])
        var page = BrowserAskPageContext(link: nil, title: "")
        page.quotes = [quote]
        let quoting = try XCTUnwrap(store.forkChat(chat.id, saying: "Why?", page: page))
        XCTAssertEqual(quoting.turns.last?.quotes.map(\.turnID), [quoting.turns[0].id])
        store.stop(quoting.id)
        XCTAssertTrue(store.attachments(for: chat.id).isEmpty)
        for id in [chat.id, fork.id] { store.stop(id) }
    }
}
