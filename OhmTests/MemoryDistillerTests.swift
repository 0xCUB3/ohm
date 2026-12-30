import OhmCore
import OhmMemory
import Synchronization
import XCTest

@testable import Ohm

/// What Ohm learns by itself, and what a turn is told and allowed without anyone asking for it.
@MainActor
final class MemoryDistillerTests: XCTestCase {
    // MARK: - Types

    /// A model that says what a test tells it to, once let through.
    private final class Model: Sendable {
        private let state = Mutex<
            (
                replies: [String?], questions: [MemoryDistillationQuestion], isHeld: Bool,
                beforeMayAsk: (@MainActor @Sendable () async -> Void)?
            )
        >(([], [], false, nil))

        var questions: [MemoryDistillationQuestion] { state.withLock { $0.questions } }

        func will(reply: String?) { state.withLock { $0.replies.append(reply) } }
        func hold(_ isHeld: Bool) { state.withLock { $0.isHeld = isHeld } }
        func beforeMayAsk(_ hook: (@MainActor @Sendable () async -> Void)?) {
            state.withLock { $0.beforeMayAsk = hook }
        }

        func answer(
            _ question: MemoryDistillationQuestion, mayAsk: @MainActor @Sendable () async -> Bool
        ) async -> String? {
            if let hook = state.withLock({ $0.beforeMayAsk }) {
                await hook()
            }
            guard await mayAsk() else { return nil }
            state.withLock { $0.questions.append(question) }
            while state.withLock({ $0.isHeld }) {
                do { try await Task.sleep(for: .milliseconds(5)) } catch { return nil }
            }
            return state.withLock { $0.replies.isEmpty ? "[]" : $0.replies.removeFirst() }
        }
    }

    // MARK: - Variables

    private let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private let suite = "ohm.distiller.tests.\(UUID().uuidString)"
    private let space = UUID()
    private let bridge = OhmDeviceLinkBridge()
    private let model = Model()
    private lazy var defaults = UserDefaults(suiteName: suite)!
    private lazy var backend = OhmLocalMemoryBackend(root: root.appending(path: "vault"), learningDefaults: defaults)
    private lazy var distiller = MemoryDistiller(
        memory: backend, defaults: defaults, pollInterval: .milliseconds(5)
    ) { [model] question, _, mayAsk in await model.answer(question, mayAsk: mayAsk) }
    private lazy var ask: AskSessionStore = {
        let store = AskSessionStore(
            local: nil, remote: OhmRemoteAskBackend(bridge: bridge),
            deviceLink: DeviceLinkSessionStore(bridge: bridge, hosting: nil),
            archive: OhmLocalArchive(url: root.appending(path: "threads.json")))
        store.isPrivateSpace = { _ in false }
        store.isSpaceLocked = { _ in false }
        store.memoryLearner = backend
        backend.ask = store
        backend.distiller = distiller
        return store
    }()
    private var context: MemoryAccessContext { .init(spaceID: space.memorySpaceID, isPrivateSpace: false) }

    // MARK: - Actions - Lifecycle

    override func tearDown() async throws {
        model.hold(false)
        await ask.shutdown()
        await backend.relieveMemoryPressure()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Actions - Learning

    func testOnlyThePersonsWordsAreLearnedAndACorrectionReplaces() async throws {
        let chat = UUID()
        model.will(
            reply: """
                ```json
                [{"action":"add","category":"preference","subject":"User","predicate":"editor","text":"The user edits \
                in Vim.","quote":"my editor of choice is Vim"},
                 {"action":"add","category":"profile","text":"The user lives in Oslo.","quote":"I live in Oslo"},
                 {"action":"explode","category":"nonsense"}]
                ```
                """)
        complete("So my editor of choice is Vim, thanks", in: chat)
        complete("Which trains go to Bergen?", in: chat)
        XCTAssertTrue(model.questions.isEmpty, "Two turns in a chat still going on are left alone.")
        complete("Book the early one", in: chat)
        try await settle()
        let first = try await notes()
        XCTAssertEqual(first.map(\.body), ["The user edits in Vim."])
        XCTAssertEqual(first.first?.metadata.sourceChatID, chat)
        let old = try XCTUnwrap(first.first)

        model.will(
            reply: """
                [{"action":"replace","category":"profile","text":"The user edits in Zed.","quote":"I moved from Vim to \
                Zed as my editor","targetID":"\(old.id)"}]
                """)
        complete("I moved from Vim to Zed as my editor", in: chat)
        XCTAssertTrue(ask.settleThread(chat))
        try await settle()
        let current = try await notes()
        XCTAssertEqual(current.map(\.body), ["The user edits in Zed."])
        XCTAssertEqual(current.first?.metadata.replacesID, old.id)
        XCTAssertTrue(model.questions.last?.body.contains(old.id) == true)
        XCTAssertTrue(model.questions.allSatisfy { $0.inputTokens <= MemoryDistillationQuestion.inputTokenLimit })
    }

    func testATurnNeverWaitsForLearningAndTakesItsPlace() async throws {
        try await backend.remember("Prefers metric units", scope: .shared, for: .init(spaceID: space, isPrivate: false))
        model.hold(true)
        model.will(reply: #"[{"action":"add","category":"project","text":"Builds a boat.","quote":"I build a boat"}]"#)
        let chat = UUID()
        complete("I build a boat", in: chat)
        XCTAssertTrue(ask.settleThread(chat))
        try await wait { self.model.questions.count == 1 }
        let told = await backend.assembleContext(for: context, query: "Plan dinner")
        XCTAssertFalse(distiller.isIdle, "The model still hasn't answered.")
        XCTAssertTrue(told.receipts.contains { $0.excerpt.contains("metric units") })
        let locked = await backend.assembleContext(
            for: .init(spaceID: space.memorySpaceID, isPrivateSpace: false, isLockedSpace: true), query: "units")
        XCTAssertTrue(locked.isEmpty)

        let running = BrowserAskTurn(id: UUID(), prompt: "Go", spaceID: space)
        let other = BrowserAskThread(id: UUID(), title: "Other", turns: [running], spaceID: space)
        ask.threads.append(other)
        distiller.giveWay()
        model.hold(false)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(model.questions.count, 1, "Nothing is asked while an agent works.")
        ask.setTurn(running.id, in: other.id) { $0.state = .stopped }
        try await settle()
        XCTAssertEqual(model.questions.count, 2)
        let bodies = try await notes().map(\.body)
        XCTAssertTrue(bodies.contains("Builds a boat."))
    }

    func testWhatThePersonTurnedOffIsNeverAsked() async throws {
        let chat = UUID()
        ask.isSpaceLocked = { _ in true }
        complete("I live in Oslo", in: chat)
        ask.isSpaceLocked = { _ in false }
        complete("My key is sk-ant-api03-\(String(repeating: "a1B2", count: 24))", in: chat)
        XCTAssertTrue(ask.settleThread(chat))
        try await settle()

        for change in [
            { $0.learnFromChats = false }, { $0.cadence = .manualOnly }, { $0.dailyTokenBudget = 100 },
        ] as [(inout MemoryLearningPreferences) -> Void] {
            var preferences = MemoryLearningPreferences()
            change(&preferences)
            preferences.save(to: defaults)
            let chat = UUID()
            complete("I live in Oslo", in: chat)
            XCTAssertTrue(ask.settleThread(chat))
            try await settle()
        }
        XCTAssertTrue(model.questions.isEmpty)
    }

    func testPastChatsTeachNothingUntilThePersonApproves() async throws {
        MemoryLearningPreferences(cadence: .manualOnly).save(to: defaults)
        complete("I live in Oslo", in: UUID())
        model.will(reply: #"[{"action":"add","category":"profile","text":"Lives in Oslo.","quote":"I live in Oslo"}]"#)
        let found = await distiller.distillPastChatsPreview(spaceID: space)
        XCTAssertEqual(found.map(\.change.text), ["Lives in Oslo."])
        let before = try await notes()
        XCTAssertTrue(before.isEmpty)
        ask.isSpaceLocked = { _ in true }
        let refused = await distiller.approve(found)
        XCTAssertTrue(refused.isEmpty)
        ask.isSpaceLocked = { _ in false }
        let saved = await distiller.approve(found)
        XCTAssertEqual(saved.map(\.kind), [.add])
    }

    func testActivityTeachesOnlyProjectsAndWaysOfWorking() {
        let question = MemoryDistillationQuestion(activity: "- domain github.com (4 days, 90 min)", notes: [])
        let changes = question.activityChanges(
            in: """
                [{"action":"add","category":"preference","text":"Likes GitHub."},
                 {"action":"add","category":"project","text":"Works on GitHub most days.","quote":"made up"}]
                """)
        XCTAssertEqual(changes.map(\.category), [.project])
        XCTAssertEqual(changes.map(\.sourceKind), [.activity])
        XCTAssertNil(changes.first?.quote)
        XCTAssertEqual(MemoryDistillationQuestion.inputTokenLimit, 900)
        XCTAssertEqual(MemoryDistillationQuestion.outputTokenLimit, 180)
        XCTAssertEqual(MemoryDistiller.foregroundBudget, .seconds(4))
        for (hours, isPluggedIn, isDue) in [(19, true, false), (20, true, true), (23, false, false), (24, false, true)]
        {
            XCTAssertEqual(
                ConsolidationTiming().isDue(secondsSinceLast: hours * 3_600, isPluggedIn: isPluggedIn), isDue)
        }
    }

    func testCheckpointsAdvanceOnlyAfterValidResultAndDrainOldestFirst() async throws {
        MemoryLearningPreferences(cadence: .daily).save(to: defaults)
        let chat = UUID()
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        ask.threads.append(BrowserAskThread(id: chat, title: "Backlog", spaceID: space))
        var turnIDs: [UUID] = []
        for index in 0..<14 {
            let id = UUID()
            turnIDs.append(id)
            let turn = BrowserAskTurn(
                id: id, prompt: "Note number \(index) mentions Oslo", state: .done,
                startedAt: base.addingTimeInterval(Double(index * 10)), spaceID: space)
            ask.update(chat) { $0.turns.append(turn) }
        }

        // Failure (nil reply) must not advance the checkpoint.
        model.will(reply: nil)
        let failed = await distiller.consolidateNow(
            chatsSince: base.addingTimeInterval(-60), now: base.addingTimeInterval(200))
        XCTAssertEqual(failed.processedTurns, 0)
        XCTAssertGreaterThan(failed.deferredTurns, 0)
        XCTAssertEqual(model.questions.count, 1)
        XCTAssertTrue(
            model.questions[0].body.contains("Note number 0"),
            "Daily distillation drains oldest-first instead of dropping earlier turns.")
        XCTAssertFalse(model.questions[0].body.contains("Note number 13"))

        // Malformed output must not advance the checkpoint either.
        model.will(reply: "not valid json")
        let malformed = await distiller.consolidateNow(
            chatsSince: base.addingTimeInterval(-60), now: base.addingTimeInterval(200))
        XCTAssertEqual(malformed.processedTurns, 0)
        XCTAssertGreaterThan(malformed.deferredTurns, 0)

        // Valid empty JSON array advances the oldest batch cleanly while leaving the tail pending.
        model.will(reply: "[]")
        let firstBatch = await distiller.consolidateNow(
            chatsSince: base.addingTimeInterval(-60), now: base.addingTimeInterval(200))
        XCTAssertEqual(firstBatch.processedTurns, 12)
        XCTAssertEqual(firstBatch.deferredTurns, 0)
        await distiller.flushCheckpoints()

        // A restarted distiller picks up ONLY the remaining 2 oldest-pending turns (12 and 13), never re-reading 0..11.
        let restarted = MemoryDistiller(
            memory: backend, defaults: defaults, pollInterval: .milliseconds(5)
        ) { [model] question, _, mayAsk in await model.answer(question, mayAsk: mayAsk) }
        let beforeRestartCount = model.questions.count
        model.will(reply: "[]")
        let tailBatch = await restarted.consolidateNow(
            chatsSince: base.addingTimeInterval(-60), now: base.addingTimeInterval(200))
        XCTAssertEqual(tailBatch.processedTurns, 2)
        XCTAssertEqual(model.questions.count, beforeRestartCount + 1)
        XCTAssertTrue(model.questions.last?.body.contains("Note number 12") == true)
        XCTAssertTrue(model.questions.last?.body.contains("Note number 13") == true)
        XCTAssertFalse(model.questions.last?.body.contains("Note number 0") == true)

        // Running again with nothing new spends zero model calls.
        let afterDoneCount = model.questions.count
        let unchanged = await restarted.consolidateNow(
            chatsSince: base.addingTimeInterval(-60), now: base.addingTimeInterval(200))
        XCTAssertEqual(unchanged.modelCalls, 0)
        XCTAssertEqual(model.questions.count, afterDoneCount)
    }

    func testDeterministicExtractorSkipsRedundantModelCall() async throws {
        MemoryLearningPreferences(cadence: .daily).save(to: defaults)
        let chat = UUID()
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        ask.threads.append(BrowserAskThread(id: chat, title: "Prefs", spaceID: space))
        ask.update(chat) {
            $0.turns.append(
                BrowserAskTurn(
                    id: UUID(), prompt: "I prefer dark mode.", state: .done, startedAt: base, spaceID: space))
            $0.turns.append(
                BrowserAskTurn(
                    id: UUID(), prompt: "We use Swift. I am planning a trip to Kyoto.", state: .done,
                    startedAt: base.addingTimeInterval(10), spaceID: space))
        }
        model.will(
            reply:
                #"[{"action":"add","category":"project","text":"Planning a trip to Kyoto.","quote":"trip to Kyoto"}]"#)
        let result = await distiller.consolidateNow(
            chatsSince: base.addingTimeInterval(-60), now: base.addingTimeInterval(20))
        XCTAssertEqual(result.processedTurns, 2)
        XCTAssertEqual(result.modelCalls, 1)
        XCTAssertEqual(model.questions.count, 1)
        XCTAssertFalse(model.questions[0].body.contains("dark mode"))
        XCTAssertFalse(model.questions[0].body.contains("We use Swift"))
        XCTAssertTrue(model.questions[0].body.contains("Kyoto"))
        let saved = try await backend.vault.listManagedNotes(spaceID: space).map(\.body)
        XCTAssertTrue(saved.contains("I prefer dark mode."))
        XCTAssertTrue(saved.contains("We use Swift."))
        XCTAssertTrue(saved.contains("Planning a trip to Kyoto."))
    }

    func testForegroundConsolidationRespectsBudgetAndLeavesBacklogPending() async throws {
        MemoryLearningPreferences(cadence: .daily).save(to: defaults)
        let chat = UUID()
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        ask.threads.append(BrowserAskThread(id: chat, title: "Slow", spaceID: space))
        ask.update(chat) {
            $0.turns.append(
                BrowserAskTurn(
                    id: UUID(), prompt: "I moved to Lisbon last autumn", state: .done,
                    startedAt: base, spaceID: space))
        }
        model.hold(true)
        let started = ContinuousClock.now
        let timedOut = await distiller.consolidateNow(
            budget: .milliseconds(120), chatsSince: base.addingTimeInterval(-60), now: base.addingTimeInterval(10))
        let elapsed = started.duration(to: ContinuousClock.now)
        XCTAssertTrue(timedOut.timedOut)
        XCTAssertEqual(timedOut.processedTurns, 0)
        XCTAssertEqual(timedOut.deferredTurns, 1)
        XCTAssertLessThan(elapsed, .seconds(2))

        model.hold(false)
        model.will(
            reply: #"[{"action":"add","category":"profile","text":"Lives in Lisbon.","quote":"moved to Lisbon"}]"#)
        let finished = await distiller.consolidateNow(
            budget: .seconds(2), chatsSince: base.addingTimeInterval(-60), now: base.addingTimeInterval(10))
        XCTAssertFalse(finished.timedOut)
        XCTAssertEqual(finished.processedTurns, 1)
        XCTAssertEqual(finished.deferredTurns, 0)
        let bodies = try await notes().map(\.body)
        XCTAssertEqual(bodies, ["Lives in Lisbon."])
    }

    func testSchedulerSkipsUnchangedScopeAndRespectsExclusionsAndLockedSpace() async throws {
        _ = ask
        let app = try BrowserMacApplication()
        let spaceModel = try XCTUnwrap(app.browser.spaceModels.first)
        let activeSpace = spaceModel.id
        final class DigestSpy: MemorySearchIndexSpy {
            let log = Mutex<[String]>([])
            func recordIndexOperation(_ operation: String) { log.withLock { $0.append(operation) } }
        }
        let spy = DigestSpy()
        let watcherState = Mutex<ActivityWatcherPreferences>(ActivityWatcherPreferences(isEnabled: true))
        let store = ContextBlockStore(
            databaseURL: root.appending(path: "activity.sqlite"), spy: spy,
            preferencesProvider: { watcherState.withLock { $0 } })
        MemoryLearningPreferences(learnFromChats: false, learnFromActivity: true, cadence: .daily).save(to: defaults)
        let scheduler = MemoryConsolidationScheduler(
            application: app, memory: backend, distiller: distiller, defaults: defaults, contextStore: store,
            watcherPreferences: { watcherState.withLock { $0 } })

        let now = Date()
        for offset in [-2.0, -1.0] {
            _ = try await store.record(
                ContextCapture(
                    capturedAt: now.addingTimeInterval(offset * 86_400), spaceID: activeSpace, kind: .webPage,
                    bundleID: "app.ohm.browser", appName: "Ohm", canonicalURL: "https://example.org/docs",
                    title: "Atlas", text: "raw"))
        }

        // First pass learns once (valid empty reply advances checkpoint).
        model.will(reply: "[]")
        let first = await scheduler.consolidateNow(now: now)
        XCTAssertEqual(first.modelCalls, 1)
        XCTAssertNotNil(defaults.object(forKey: MemoryConsolidationScheduler.activityKey))

        // Unchanged second pass does 0 scans and 0 model calls.
        let scansBefore = spy.log.withLock { $0.filter { $0 == "context:digest-scan" }.count }
        let second = await scheduler.consolidateNow(now: now)
        XCTAssertEqual(second.modelCalls, 0)
        XCTAssertEqual(spy.log.withLock { $0.filter { $0 == "context:digest-scan" }.count }, scansBefore)

        // Adding a new recurring capture invalidates generation and re-evaluates once.
        for offset in [-2.0, -1.0] {
            _ = try await store.record(
                ContextCapture(
                    capturedAt: now.addingTimeInterval(offset * 86_400), spaceID: activeSpace, kind: .webPage,
                    bundleID: "app.ohm.browser", appName: "Ohm", canonicalURL: "https://github.com/ohm",
                    title: "Ohm", text: "raw"))
        }
        model.will(reply: "[]")
        let third = await scheduler.consolidateNow(now: now)
        XCTAssertEqual(third.modelCalls, 1)

        // Excluding the recurring domain prevents it from reaching the model.
        watcherState.withLock { $0.excludedDomains = ["example.org"] }
        let callsBeforeExclusion = model.questions.count
        model.will(reply: "[]")
        let afterExclusion = await scheduler.consolidateNow(now: now)
        XCTAssertEqual(afterExclusion.modelCalls, 1)
        XCTAssertEqual(model.questions.count, callsBeforeExclusion + 1)
        XCTAssertFalse(model.questions.last?.body.contains("example.org") == true)

        // Locking the Space prevents scanning or learning from it even after a new capture.
        watcherState.withLock { $0.excludedDomains = [] }
        app.browser.setSpaceLock(true, in: activeSpace)
        let lockedModel = try XCTUnwrap(app.browser.spaceModel(activeSpace))
        XCTAssertTrue(app.spaceAccess.isLocked(lockedModel))
        _ = try await store.record(
            ContextCapture(
                capturedAt: now.addingTimeInterval(60), spaceID: activeSpace, kind: .webPage,
                bundleID: "app.ohm.browser", appName: "Ohm", canonicalURL: "https://example.org/secret",
                title: "Secret", text: "raw"))
        let locked = await scheduler.consolidateNow(now: now)
        XCTAssertEqual(locked.modelCalls, 0)
    }

    func testMayAskRevalidatesSpaceLockLearningOptOutAndActivityGenerationBeforeDispatch() async throws {
        MemoryLearningPreferences(learnFromChats: true, learnFromActivity: true, cadence: .daily).save(to: defaults)
        let chat = UUID()
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        ask.threads.append(BrowserAskThread(id: chat, title: "Race", spaceID: space))
        ask.update(chat) {
            $0.turns.append(
                BrowserAskTurn(
                    id: UUID(), prompt: "I am building a wooden kayak", state: .done, startedAt: base, spaceID: space))
        }

        // 1. Space locks right before model dispatch -> aborted, 0 calls, 0 tokens spent, checkpoint untouched.
        let beforeTokens = DistillationBudget(limit: 32_768, defaults: defaults).spent
        model.beforeMayAsk { [weak self] in
            self?.ask.isSpaceLocked = { _ in true }
        }
        model.will(reply: #"[{"action":"add","category":"project","text":"Builds a kayak.","quote":"wooden kayak"}]"#)
        let lockedRace = await distiller.consolidateNow(
            chatsSince: base.addingTimeInterval(-60), now: base.addingTimeInterval(10))
        XCTAssertEqual(lockedRace.modelCalls, 0)
        XCTAssertEqual(lockedRace.processedTurns, 0)
        XCTAssertEqual(lockedRace.deferredTurns, 1)
        XCTAssertTrue(model.questions.isEmpty)
        XCTAssertEqual(DistillationBudget(limit: 32_768, defaults: defaults).spent, beforeTokens)

        // 2. Learning opt-out right before dispatch -> aborted, 0 calls, checkpoint untouched.
        ask.isSpaceLocked = { _ in false }
        model.beforeMayAsk { [defaults] in
            MemoryLearningPreferences(learnFromChats: false, learnFromActivity: true, cadence: .daily)
                .save(to: defaults)
        }
        let optOutRace = await distiller.consolidateNow(
            chatsSince: base.addingTimeInterval(-60), now: base.addingTimeInterval(10))
        XCTAssertEqual(optOutRace.modelCalls, 0)
        XCTAssertEqual(optOutRace.processedTurns, 0)
        XCTAssertEqual(optOutRace.deferredTurns, 1)
        XCTAssertTrue(model.questions.isEmpty)

        // 3. Activity generation changes right before dispatch -> aborted, 0 calls, activity checkpoint untouched.
        MemoryLearningPreferences(learnFromChats: true, learnFromActivity: true, cadence: .daily).save(to: defaults)
        let isCurrentFlag = Mutex<Bool>(true)
        model.beforeMayAsk {
            isCurrentFlag.withLock { $0 = false }
        }
        let activity = MemoryDistiller.Activity(
            spaceID: space, summary: "- domain example.org (3 days, 45 min)",
            generation: 7, exclusionFingerprint: "ex", fingerprint: "fp", dayBucket: 1
        ) {
            isCurrentFlag.withLock { $0 }
        }
        let activityRace = await distiller.consolidate(chatsSince: nil, activities: [activity])
        XCTAssertEqual(activityRace.modelCalls, 0)
        XCTAssertEqual(activityRace.processedScopes, 0)
        XCTAssertEqual(activityRace.deferredScopes, 1)
        XCTAssertTrue(model.questions.isEmpty)
        XCTAssertFalse(
            distiller.shouldSkipActivityScope(
                activity.scopeKey, generation: 7, exclusionFingerprint: "ex", dayBucket: 1))

        // Clearing the hook allows the deferred turn to process cleanly on the next pass.
        model.beforeMayAsk(nil)
        let recovered = await distiller.consolidateNow(
            chatsSince: base.addingTimeInterval(-60), now: base.addingTimeInterval(10))
        XCTAssertEqual(recovered.modelCalls, 1)
        XCTAssertEqual(recovered.processedTurns, 1)
        XCTAssertEqual(recovered.deferredTurns, 0)
    }

    func testBlockedPassAndVaultWriteFailuresPreserveCheckpointsAndTimestamps() async throws {
        _ = ask
        let app = try BrowserMacApplication()
        let watcherState = Mutex<ActivityWatcherPreferences>(ActivityWatcherPreferences(isEnabled: true))
        let store = ContextBlockStore(
            databaseURL: root.appending(path: "activity-blocked.sqlite"),
            preferencesProvider: { watcherState.withLock { $0 } })
        MemoryLearningPreferences(learnFromChats: true, learnFromActivity: true, cadence: .daily).save(to: defaults)
        let scheduler = MemoryConsolidationScheduler(
            application: app, memory: backend, distiller: distiller, defaults: defaults, contextStore: store,
            watcherPreferences: { watcherState.withLock { $0 } })

        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let priorChatsDate = base.addingTimeInterval(-3_600)
        defaults.set(priorChatsDate, forKey: MemoryConsolidationScheduler.chatsKey)
        let chat = UUID()
        ask.threads.append(BrowserAskThread(id: chat, title: "Blocked", spaceID: space))
        ask.update(chat) {
            $0.turns.append(
                BrowserAskTurn(
                    id: UUID(), prompt: "We are migrating our build to Swift 6", state: .done,
                    startedAt: base, spaceID: space))
        }

        // Another running chat blocks the pass -> wasBlocked is true and daily timestamp stays unchanged.
        let runningTurn = BrowserAskTurn(id: UUID(), prompt: "Working...", state: .running, spaceID: space)
        let activeThread = BrowserAskThread(id: UUID(), title: "Active", turns: [runningTurn], spaceID: space)
        ask.threads.append(activeThread)
        let blocked = await scheduler.consolidateNow(now: base.addingTimeInterval(120))
        XCTAssertTrue(blocked.wasBlocked)
        XCTAssertTrue(blocked.hasDeferredWork)
        XCTAssertEqual(defaults.object(forKey: MemoryConsolidationScheduler.chatsKey) as? Date, priorChatsDate)
        ask.setTurn(runningTurn.id, in: activeThread.id) { $0.state = .stopped }

        // Force vault write failures by placing regular files where `global`, `projects`, and `spaces` must live.
        let vaultRoot = await backend.vault.rootDirectory
        try FileManager.default.createDirectory(at: vaultRoot, withIntermediateDirectories: true)
        let blockers = ["global", "projects", "spaces"].map { vaultRoot.appending(path: $0) }
        for blocker in blockers { try Data("block".utf8).write(to: blocker) }

        // Chat distillation write failure must defer the turn and preserve daily timestamp.
        model.will(
            reply: #"[{"action":"add","category":"project","text":"Migrating to Swift 6.","quote":"Swift 6"}]"#)
        let failedChatWrite = await scheduler.consolidateNow(now: base.addingTimeInterval(120))
        XCTAssertEqual(failedChatWrite.processedTurns, 0)
        XCTAssertEqual(failedChatWrite.deferredTurns, 1)
        XCTAssertEqual(defaults.object(forKey: MemoryConsolidationScheduler.chatsKey) as? Date, priorChatsDate)

        // Deterministic extraction write failure must also defer the turn and skip model call.
        let detChat = UUID()
        ask.threads.append(BrowserAskThread(id: detChat, title: "Det", spaceID: space))
        ask.update(detChat) {
            $0.turns.append(
                BrowserAskTurn(
                    id: UUID(), prompt: "I prefer dark mode.", state: .done,
                    startedAt: base.addingTimeInterval(10), spaceID: space))
        }
        let callsBeforeDet = model.questions.count
        model.will(
            reply: #"[{"action":"add","category":"project","text":"Migrating to Swift 6.","quote":"Swift 6"}]"#)
        let failedDetWrite = await distiller.consolidateNow(
            chatsSince: base.addingTimeInterval(-60), now: base.addingTimeInterval(120))
        XCTAssertEqual(failedDetWrite.processedTurns, 0)
        XCTAssertEqual(failedDetWrite.deferredTurns, 2)
        XCTAssertEqual(model.questions.count, callsBeforeDet + 1)

        // Activity distillation write failure must defer the scope and leave its checkpoint unrecorded.
        let activity = MemoryDistiller.Activity(
            spaceID: space, summary: "- domain example.org (4 days, 90 min)",
            generation: 11, exclusionFingerprint: "ex", fingerprint: "fp", dayBucket: 2
        ) { true }
        model.will(reply: #"[{"action":"add","category":"project","text":"Works on example.org."}]"#)
        let failedActivityWrite = await distiller.consolidate(chatsSince: nil, activities: [activity])
        XCTAssertEqual(failedActivityWrite.processedScopes, 0)
        XCTAssertEqual(failedActivityWrite.deferredScopes, 1)
        XCTAssertFalse(
            distiller.shouldSkipActivityScope(
                activity.scopeKey, generation: 11, exclusionFingerprint: "ex", dayBucket: 2))

        // Removing the blockers allows retries to succeed and advance the daily timestamp.
        for blocker in blockers { try FileManager.default.removeItem(at: blocker) }
        model.will(
            reply: #"[{"action":"add","category":"project","text":"Migrating to Swift 6.","quote":"Swift 6"}]"#)
        let passDate = base.addingTimeInterval(240)
        let recovered = await scheduler.consolidateNow(now: passDate)
        XCTAssertFalse(recovered.wasBlocked)
        XCTAssertEqual(recovered.processedTurns, 2)
        XCTAssertEqual(recovered.deferredTurns, 0)
        XCTAssertEqual(defaults.object(forKey: MemoryConsolidationScheduler.chatsKey) as? Date, passDate)
    }

    func testBacklogBeyond64TurnsIsNeverDroppedAndHoldsDailyTimestampUntilComplete() async throws {
        _ = ask
        let app = try BrowserMacApplication()
        let store = ContextBlockStore(databaseURL: root.appending(path: "activity-backlog.sqlite"))
        MemoryLearningPreferences(learnFromChats: true, learnFromActivity: false, cadence: .daily).save(to: defaults)
        let scheduler = MemoryConsolidationScheduler(
            application: app, memory: backend, distiller: distiller, defaults: defaults, contextStore: store)

        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let priorChatsDate = base.addingTimeInterval(-3_600)
        defaults.set(priorChatsDate, forKey: MemoryConsolidationScheduler.chatsKey)
        let chat = UUID()
        ask.threads.append(BrowserAskThread(id: chat, title: "Large Backlog", spaceID: space))
        let totalTurns = 70
        for index in 0..<totalTurns {
            ask.update(chat) {
                $0.turns.append(
                    BrowserAskTurn(
                        id: UUID(), prompt: "Backlog entry \(index) mentions Oslo", state: .done,
                        startedAt: base.addingTimeInterval(Double(index * 10)), spaceID: space))
            }
        }

        // First 5 passes process 12 each (60 turns) while keeping the daily timestamp pinned.
        var seenEntries = Set<Int>()
        for pass in 0..<5 {
            model.will(reply: "[]")
            let result = await scheduler.consolidateNow(now: base.addingTimeInterval(1_000 + Double(pass)))
            XCTAssertEqual(result.processedTurns, 12)
            XCTAssertEqual(result.deferredTurns, 0)
            XCTAssertTrue(result.hasRemainingWork)
            XCTAssertEqual(
                defaults.object(forKey: MemoryConsolidationScheduler.chatsKey) as? Date, priorChatsDate,
                "Daily timestamp must not advance while backlog turns remain.")
            let lastBody = try XCTUnwrap(model.questions.last?.body)
            for index in 0..<totalTurns where lastBody.contains("Backlog entry \(index) ") {
                seenEntries.insert(index)
            }
        }

        // Flush and reload a fresh distiller + scheduler to confirm overflow turns (64..69) survived restart.
        await distiller.flushCheckpoints()
        let reloadedDistiller = MemoryDistiller(
            memory: backend, defaults: defaults, pollInterval: .milliseconds(5)
        ) { [model] question, _, mayAsk in await model.answer(question, mayAsk: mayAsk) }
        let reloadedScheduler = MemoryConsolidationScheduler(
            application: app, memory: backend, distiller: reloadedDistiller, defaults: defaults, contextStore: store)

        let finalDate = base.addingTimeInterval(2_000)
        model.will(reply: "[]")
        let finalPass = await reloadedScheduler.consolidateNow(now: finalDate)
        XCTAssertEqual(finalPass.processedTurns, 10)
        XCTAssertEqual(finalPass.deferredTurns, 0)
        XCTAssertFalse(finalPass.hasRemainingWork)
        XCTAssertEqual(defaults.object(forKey: MemoryConsolidationScheduler.chatsKey) as? Date, finalDate)

        let finalBody = try XCTUnwrap(model.questions.last?.body)
        for index in 0..<totalTurns where finalBody.contains("Backlog entry \(index) ") {
            seenEntries.insert(index)
        }
        XCTAssertEqual(seenEntries.count, totalTurns, "Every eligible turn (0..69) must be distilled without drops.")
    }

    // MARK: - Actions - Turns

    func testOnlyASteeredTurnIsToldToFinishWhatItCutShort() {
        func request(_ prompt: String, steer: Bool, after turns: [BrowserAskTurn] = []) -> BrowserAskTurnRequest {
            BrowserAskTurnRequest(
                threadID: UUID(), turnID: UUID(), prompt: prompt, steer: steer, providerID: nil, modelID: nil,
                effortID: nil, workspacePath: nil, clearWorkspace: false, hostDeviceID: nil, remoteSessionID: nil,
                page: nil, priorTurns: turns)
        }
        let cut = BrowserAskTurn(id: UUID(), prompt: "Compare the three flats", state: .redirected)
        let steer = request("btw which model is this?", steer: true)
        let cue = OhmMacAskBackend.steerCue(for: steer)
        XCTAssertTrue(cue?.contains("continue and finish the interrupted task") == true)
        XCTAssertFalse(steer.prompt.contains("interrupted task"), "The chat shows the message alone.")
        XCTAssertNil(OhmMacAskBackend.steerCue(for: request("Thanks", steer: false)))

        let kept = OhmMacAskBackend.keepingInterrupted(cut, in: steer)
        XCTAssertTrue(
            OhmMacAskBackend.steerCue(for: kept)?.contains("Compare the three flats") == true,
            "Fallback steer cue preserves the interrupted original prompt.")
        XCTAssertEqual(
            OhmMacAskBackend.handoffTurns(from: kept.priorTurns).map(\.text), ["Compare the three flats"])
        XCTAssertEqual(OhmMacAskBackend.keepingInterrupted(cut, in: kept).priorTurns.count, 1)
        XCTAssertTrue(
            OhmMacAskBackend.keepingInterrupted(cut, in: request("Thanks", steer: false)).priorTurns.isEmpty)
    }

    func testOnDeviceTurnsAreToldALittleWithReceiptsOfJustThat() throws {
        let receipts = (0..<9).map { index in
            MemoryDeliveryReceipt(
                blockID: "\(index)", title: "", filePath: "", scopeLabel: "", matchReason: .spaceRule, score: 0,
                excerpt: "Note \(index) " + String(repeating: "x", count: 150), tokenCost: 40)
        }
        let told = try XCTUnwrap(OhmTurnMemory(briefingTitle: "Memory", briefed: receipts, routed: .empty).onDevice())
        XCTAssertLessThanOrEqual(told.text.count, 600)
        XCTAssertFalse(told.receipts.isEmpty)
        XCTAssertLessThan(told.receipts.count, receipts.count)
        for receipt in receipts {
            XCTAssertEqual(
                told.text.contains("Note \(receipt.blockID) "), told.receipts.contains { $0.blockID == receipt.blockID }
            )
        }
        XCTAssertNil(OhmTurnMemory.empty.onDevice())
    }

    // MARK: - Actions - Browsing

    func testACourseNumberFindsItsPageInALongQuestion() {
        let history = [
            visit("https://canvas.mit.edu/courses/1", "18.335 Home"), visit("https://example.com/118.3350", "Parts"),
            visit("https://news.example/", "Find the best summer sale"),
            visit("https://piazza.com/", "Piazza", count: 9),
        ]
        let recall = BrowsingRecall("can you find me the best review sheet from 18.335 before tuesday morning")
        XCTAssertEqual(recall.matches(in: history, limit: 3).first?.entry.url, "https://canvas.mit.edu/courses/1")
        XCTAssertFalse(recall.matches(in: history, limit: 9).contains { $0.entry.url.contains("118.3350") })

        let sites = BrowsingRecall.frequentSites(in: history, excludedDomains: ["example.com", "news.example"])
        XCTAssertEqual(sites.map(\.host), ["piazza.com", "canvas.mit.edu"])
        let many = (0..<9).map { visit("https://site\($0).example/", String(repeating: "Long title ", count: 9)) }
        let line = BrowsingRecall.line(for: BrowsingRecall.frequentSites(in: many, excludedDomains: [])) {
            text, limit in
            String(text.prefix(limit))
        }
        XCTAssertLessThanOrEqual(MemoryRouter.estimatedTokens(line ?? ""), 80)
    }

    // MARK: - Actions - Full Access

    func testFullAccessInAFolderIsHonoredAndNeverOverridesALogin() async throws {
        let app = try BrowserMacApplication()
        let ask = app.ohm.activate().ask
        func bridge(_ dial: TrustDialMode) -> OhmOhmBrowserBridge {
            let path = root.appending(path: dial.rawValue).path
            var settings = ChatFolderSettings()
            settings.dial = dial
            var folder = ChatFolder(path: path)
            folder.settings = settings
            ask.folders[path] = folder
            let chat = BrowserAskThread(id: UUID(), title: "Chat", workspacePath: path)
            ask.threads.append(chat)
            return OhmOhmBrowserBridge(application: app, agentID: chat.id)
        }
        XCTAssertEqual(bridge(.ask).vaultAsker, .ask)
        XCTAssertEqual(bridge(.handsFree).vaultAsker, .fullAccess)
        XCTAssertTrue(app.vault.isInFullAccess(), "The owner's approval covers a folder in Full Access too.")

        let owners = OwnersYesCheck()
        XCTAssertTrue(owners.stands(isPersonHere: false, hasFullAccess: false))
        XCTAssertFalse(owners.stands(isPersonHere: false, hasFullAccess: true))
        XCTAssertFalse(owners.stands(isPersonHere: true, hasFullAccess: false))

        let vault = OhmAgentVaultController(isolated: true, defaults: defaults, deviceAuthenticator: Owner())
        vault.isDeviceUnlocked = { true }
        vault.isInFullAccess = { true }
        let (never, always, plain) = (UUID(), UUID(), UUID())
        vault.setOwnPolicy(.never, of: never)
        vault.setOwnPolicy(.ask, of: always)
        for asker in [VaultAsker.fullAccess, .linkedDevice(hasFullAccess: true)] {
            for id in [never, always, plain] {
                vault.allow(id, asOwner: owners.stands(isPersonHere: false, hasFullAccess: true))
            }
            let (refused, asked, used) = (
                await vault.agentPolicy(for: never, asker: asker), await vault.agentPolicy(for: always, asker: asker),
                await vault.agentPolicy(for: plain, asker: asker)
            )
            XCTAssertEqual(refused, .never)
            XCTAssertEqual(asked, asker == .fullAccess ? .ask : .never)
            XCTAssertEqual(used, .whileUnlocked)
        }
    }

    // MARK: - Helpers

    private final class Owner: BrowserDeviceAuthenticating {
        func authenticate(reason: String) async throws -> Bool { true }
    }

    private func complete(_ text: String, in chat: UUID) {
        let turn = BrowserAskTurn(id: UUID(), prompt: text, spaceID: space)
        if ask.threadMetadata(chat) == nil {
            ask.threads.append(BrowserAskThread(id: chat, title: "Chat", spaceID: space))
        }
        ask.update(chat) { $0.turns.append(turn) }
        ask.setTurn(turn.id, in: chat) { $0.state = .done }
    }

    private func visit(_ address: String, _ title: String, count: Int = 1) -> HistoryEntryState {
        HistoryEntryState(
            id: UUID(), url: address, title: title, firstVisitedAt: .now, lastVisitedAt: .now, visitCount: count)
    }

    private func notes() async throws -> [MemoryNoteRecord] {
        try await backend.vault.listManagedNotes(spaceID: space).filter { $0.metadata.sourceKind == .chat }
    }

    private func settle() async throws { try await wait { self.distiller.isIdle } }

    private func wait(until isMet: () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<600 where !isMet() { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(isMet(), "It took too long.", line: line)
    }
}
