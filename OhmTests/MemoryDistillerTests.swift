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
        private let state = Mutex<(replies: [String], questions: [MemoryDistillationQuestion], isHeld: Bool)>(
            ([], [], false))

        var questions: [MemoryDistillationQuestion] { state.withLock { $0.questions } }

        func will(reply: String) { state.withLock { $0.replies.append(reply) } }
        func hold(_ isHeld: Bool) { state.withLock { $0.isHeld = isHeld } }

        func answer(_ question: MemoryDistillationQuestion, mayAsk: @MainActor @Sendable () -> Bool) async -> String? {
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
        for (hours, isPluggedIn, isDue) in [(19, true, false), (20, true, true), (23, false, false), (24, false, true)]
        {
            XCTAssertEqual(
                ConsolidationTiming().isDue(secondsSinceLast: hours * 3_600, isPluggedIn: isPluggedIn), isDue)
        }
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

    func testAPrivateOrLockedSpaceTellsNoSites() async throws {
        let app = try BrowserMacApplication()
        let bridge = OhmOhmBrowserBridge(application: app)
        let space = try XCTUnwrap(app.browser.shownSpace)
        app.browser.seedVisit(to: try XCTUnwrap(URL(string: "https://canvas.mit.edu/")), titled: "Dashboard")
        func told(isPrivate: Bool = false, first: Bool = true) async -> String? {
            await bridge.proactiveContext(
                for: "hello", access: .init(spaceID: space.id.memorySpaceID, isPrivateSpace: isPrivate),
                excludingThreadID: UUID(), includesFrequentSites: first)
        }
        let open = await told()
        XCTAssertTrue(open?.contains("Frequent sites in this Space: canvas.mit.edu (Dashboard)") == true, open ?? "nil")
        let later = await told(first: false)
        XCTAssertNil(later)
        let inPrivate = await told(isPrivate: true)
        XCTAssertNil(inPrivate)
        app.browser.setSpaceLock(true, in: space.id)
        app.spaceAccess.lock(space.id)
        let locked = await told()
        XCTAssertNil(locked)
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
        try await backend.vault.listManagedNotes(spaceID: space, sourceKind: .chat)
    }

    private func settle() async throws { try await wait { self.distiller.isIdle } }

    private func wait(until isMet: () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<600 where !isMet() { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(isMet(), "It took too long.", line: line)
    }
}
