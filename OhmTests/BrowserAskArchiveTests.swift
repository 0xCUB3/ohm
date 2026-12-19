import XCTest

@testable import Ohm

/// A paired Mac's memory notes stay on that Mac: Ask saves no note text for
/// its threads, so a note forgotten there never lingers on this device.
final class BrowserAskArchiveTests: XCTestCase {
    @MainActor
    func testSelectionDismissPreservesSubmittedAnswerAndLeavesEmptyDismissalClean() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AskSessionStore(
            local: nil, remote: StubRemoteAskBackend(receipts: [:]),
            deviceLink: DeviceLinkSessionStore(bridge: OhmDeviceLinkBridge(), hosting: nil),
            archive: OhmLocalArchive<[BrowserAskThread]>(url: dir.appending(path: "threads.json")))
        let dot = OrbitSelectionDotController()
        let anchor = OrbitSelectionDotController.Anchor(
            exact: "Five rides", tabID: UUID(), copiedLink: nil, pageTitle: nil,
            dotNormalizedX: 0.5, dotNormalizedY: 0.5, columnRightNormalized: 0.8)
        dot.showDot(anchor: anchor)
        dot.expandFromDot()
        dot.dismiss()
        XCTAssertNil(dot.anchor)
        XCTAssertTrue(store.threads.isEmpty)

        dot.showDot(anchor: anchor)
        dot.expandFromDot()
        dot.submit(ask: store, spaceID: nil)
        let kept = try XCTUnwrap(dot.promote())
        dot.dismiss()
        XCTAssertEqual(store.thread(kept)?.title, "Five rides")
        let turn = try XCTUnwrap(store.thread(kept)?.turns.first)
        XCTAssertEqual(turn.prompt, "Is this accurate?")
        let page = try XCTUnwrap(turn.attachedPage)
        XCTAssertEqual(page.selection, anchor.exact)
        XCTAssertTrue(page.modelPrompt(for: turn.prompt).contains(anchor.exact))
        let restored = try JSONDecoder().decode(BrowserAskTurn.self, from: JSONEncoder().encode(turn))
        XCTAssertEqual(restored.attachedPage, page)
        XCTAssertFalse(dot.isExpanded)

        dot.showDot(anchor: anchor)
        dot.expandFromDot()
        dot.submit(ask: store, spaceID: nil)
        let submitted = try XCTUnwrap(dot.activeThreadID)
        dot.dismiss()
        XCTAssertNotNil(store.thread(submitted))
        XCTAssertNotNil(store.thread(kept))
    }

    func testLegacyPageDoesNotChangeTheQuestion() throws {
        let data = Data(#"{"title":"Existing page","address":"https://example.org"}"#.utf8)
        let page = try JSONDecoder().decode(BrowserAskPageContext.self, from: data)
        XCTAssertNil(page.selection)
        XCTAssertEqual(page.modelPrompt(for: "Summarize"), "Summarize")
    }

    func testSavedThreadsKeepNoNoteTextFromAPairedMac() throws {
        var turn = BrowserAskTurn(id: UUID(), prompt: "Compile it")
        turn.memoryReceipts = [
            BrowserAskMemoryReceipt(
                id: "overleaf", title: "Overleaf", filePath: "sites/overleaf.md", scopeLabel: "This Space",
                matchReason: "This site", score: 3, excerpt: "Compile with latexmk.", tokenCost: 6)
        ]
        let local = BrowserAskThread(id: UUID(), title: "Here", turns: [turn])
        var remote = local
        remote.hostDeviceID = UUID()

        let saved = try JSONDecoder().decode(
            [BrowserAskThread].self, from: JSONEncoder().encode([local.archived, remote.archived]))

        XCTAssertEqual(saved[0].turns[0].memoryReceipts[0].excerpt, "Compile with latexmk.")
        XCTAssertNil(saved[1].turns[0].memoryReceipts[0].excerpt)
        XCTAssertEqual(saved[1].turns[0].memoryReceipts[0].id, "overleaf")
    }

    @MainActor
    func testLegacyArchiveScrubsRemoteExcerptsAndOfflineRefreshClearsCachedExcerpts() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let archive = OhmLocalArchive<[BrowserAskThread]>(url: tempDir.appending(path: "threads.json"))

        let hostID = UUID()
        let sessionID = UUID()
        let messageID = UUID()
        let receipt = BrowserAskMemoryReceipt(
            id: "overleaf", title: "Overleaf", filePath: "sites/overleaf.md", scopeLabel: "This Space",
            matchReason: "This site", score: 3, excerpt: "Legacy excerpt on disk.", tokenCost: 6)
        var turn = BrowserAskTurn(id: UUID(), prompt: "Compile it", state: .done)
        turn.remoteMessageID = messageID
        turn.memoryReceipts = [receipt]
        var remoteThread = BrowserAskThread(id: UUID(), title: "Remote", hostDeviceID: hostID, turns: [turn])
        remoteThread.remoteSessionID = sessionID
        archive.write([remoteThread])

        let remote = StubRemoteAskBackend(receipts: [messageID: [receipt]])
        let deviceLink = DeviceLinkSessionStore(bridge: OhmDeviceLinkBridge(), hosting: nil)
        let store = AskSessionStore(local: nil, remote: remote, deviceLink: deviceLink, archive: archive)

        // Legacy archive is scrubbed both in memory and back to disk on load.
        XCTAssertNil(store.thread(remoteThread.id)?.turns.first?.memoryReceipts.first?.excerpt)
        XCTAssertNil(archive.read()?.first?.turns.first?.memoryReceipts.first?.excerpt)

        // Online refresh populates the live excerpt from the Mac.
        await store.refreshMemoryReceipts(in: remoteThread.id)
        XCTAssertEqual(
            store.thread(remoteThread.id)?.turns.first?.memoryReceipts.first?.excerpt, "Legacy excerpt on disk.")

        // Offline refresh clears a populated cached excerpt on network failure.
        remote.receipts = nil
        await store.refreshMemoryReceipts(in: remoteThread.id)
        XCTAssertNil(store.thread(remoteThread.id)?.turns.first?.memoryReceipts.first?.excerpt)

        // Switching Macs during an in-flight refresh ignores the stale old-Mac response.
        remote.receipts = [messageID: [receipt]]
        remote.holdNextFetch = true
        let refreshTask = Task { await store.refreshMemoryReceipts(in: remoteThread.id) }
        await remote.waitForFetchStart()
        store.setHost(UUID(), for: remoteThread.id)
        remote.releaseHeldFetch()
        await refreshTask.value
        XCTAssertNil(store.thread(remoteThread.id)?.turns.first?.memoryReceipts.first?.excerpt)
    }

    @MainActor
    func testSidebarTriageWorkingAndSettledFlow() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = OhmLocalArchive<[BrowserAskThread]>(url: dir.appending(path: "threads.json"))

        let doneTurn = BrowserAskTurn(id: UUID(), prompt: "Summarize", reply: "Summary", state: .done)
        let activeThread = BrowserAskThread(id: UUID(), title: "Active Thread", turns: [doneTurn])
        var pinnedThread = BrowserAskThread(id: UUID(), title: "Pinned Thread", turns: [doneTurn])
        pinnedThread.isPinned = true
        var settledThread = BrowserAskThread(id: UUID(), title: "Settled Thread", turns: [doneTurn])
        settledThread.settledAt = Date().addingTimeInterval(-300)
        archive.write([activeThread, pinnedThread, settledThread])

        let store = AskSessionStore(
            local: nil, remote: StubRemoteAskBackend(receipts: [:]),
            deviceLink: DeviceLinkSessionStore(bridge: OhmDeviceLinkBridge(), hosting: nil),
            archive: archive)

        let initial = store.triageBuckets(workingShelfEnabled: true)
        XCTAssertEqual(initial.pinned.map(\.id), [pinnedThread.id])
        XCTAssertEqual(initial.active.map(\.id), [activeThread.id])
        XCTAssertEqual(initial.settled.map(\.id), [settledThread.id])

        // Settling moves an active thread into the Settled shelf.
        XCTAssertTrue(store.settleThread(activeThread.id))
        XCTAssertTrue(store.thread(activeThread.id)?.isSettled == true)
        XCTAssertEqual(store.triageBuckets(workingShelfEnabled: true).active.count, 0)
        XCTAssertEqual(store.triageBuckets(workingShelfEnabled: true).settled.count, 2)

        // Marking unread wakes a settled thread back into Active; selecting clears unread.
        store.markUnread(activeThread.id)
        XCTAssertTrue(store.thread(activeThread.id)?.hasUnread == true)
        XCTAssertFalse(store.thread(activeThread.id)?.isSettled == true)
        store.selectThread(activeThread.id)
        XCTAssertFalse(store.thread(activeThread.id)?.hasUnread == true)

        // Un-settling brings a settled thread back to Active.
        store.unsettleThread(settledThread.id)
        XCTAssertFalse(store.thread(settledThread.id)?.isSettled == true)

        // Unified shell status excludes settled, read active, and empty draft threads;
        // drawer close auto-settles idle unpinned threads while leaving pinned threads active.
        let emptyDraft = store.startThread(select: false)
        XCTAssertEqual(emptyDraft.lifecycleState, .draft)
        XCTAssertFalse(emptyDraft.surfacesInShellStatus)

        store.markUnread(activeThread.id)
        XCTAssertEqual(store.thread(activeThread.id)?.lifecycleState, .unreadDone)
        XCTAssertEqual(store.shellStatusThreads().map(\.id), [activeThread.id])

        XCTAssertTrue(store.settleIfIdleFromDrawer(activeThread.id))
        XCTAssertEqual(store.thread(activeThread.id)?.lifecycleState, .settled)
        XCTAssertTrue(store.shellStatusThreads().isEmpty)

        // Pinned threads are never auto-settled on drawer close.
        XCTAssertFalse(store.settleIfIdleFromDrawer(pinnedThread.id))
        XCTAssertFalse(store.thread(pinnedThread.id)?.isSettled == true)
    }

    func testSidebarRowLayoutNormalizationAndPresets() throws {
        var layout = AskSidebarRowLayout.default
        XCTAssertEqual(layout.matchingPreset, .standard)
        XCTAssertTrue(layout.isDefault)

        // Title can never be hidden.
        layout = layout.moving(tokenID: AskSidebarRowItem.title.rawValue, to: .hidden)
        XCTAssertFalse(layout.hidden.contains { $0.item == .title })

        // Compact preset puts title on top and workspace+status on bottom.
        let compact = layout.applying(preset: .compact)
        XCTAssertEqual(compact.matchingPreset, .compact)
        XCTAssertEqual(compact.top.map(\.item), [.title])
        XCTAssertTrue(compact.middle.isEmpty)

        // Codable round-trip preserves toggles and custom layout.
        var custom = compact.togglingCompact(tokenID: AskSidebarRowItem.workspace.rawValue)
        custom.titleWraps = true
        custom.uniformHeight = true
        let decoded = try JSONDecoder().decode(AskSidebarRowLayout.self, from: JSONEncoder().encode(custom))
        XCTAssertEqual(decoded.normalized(), custom.normalized())
        XCTAssertTrue(decoded.titleWraps)
        XCTAssertTrue(decoded.uniformHeight)
    }

    func testTurnAttachmentsPersistAcrossReload() throws {
        let attachment = BrowserAskAttachment(fileURL: URL(fileURLWithPath: "/tmp/spec.pdf"))
        let turn = BrowserAskTurn(
            id: UUID(),
            prompt: "Summarize this PDF",
            reply: "Summary",
            state: .done,
            attachments: [attachment]
        )
        let data = try JSONEncoder().encode(turn)
        let decoded = try JSONDecoder().decode(BrowserAskTurn.self, from: data)
        XCTAssertEqual(decoded.attachments, [attachment])
    }

    func testTurnProviderIDPersistsAndLegacyDecodesAsNil() throws {
        let turn = BrowserAskTurn(
            id: UUID(),
            prompt: "Explain this diff",
            reply: "Looks good",
            state: .done,
            providerID: "antigravity",
            modelID: "gemini-4-neon",
            modelTitle: "Gemini 4 Neon"
        )
        let encoded = try JSONEncoder().encode(turn)
        let decoded = try JSONDecoder().decode(BrowserAskTurn.self, from: encoded)
        XCTAssertEqual(decoded.providerID, "antigravity")
        XCTAssertEqual(decoded.modelID, "gemini-4-neon")
        XCTAssertEqual(decoded.modelTitle, "Gemini 4 Neon")

        let legacyJSON = Data(#"{"id":"\#(UUID().uuidString)","prompt":"Old turn","state":{"done":{}}}"#.utf8)
        let legacyDecoded = try JSONDecoder().decode(BrowserAskTurn.self, from: legacyJSON)
        XCTAssertNil(legacyDecoded.providerID)
        XCTAssertNil(legacyDecoded.modelID)
        XCTAssertNil(legacyDecoded.modelTitle)
    }

    @MainActor
    func testSendStampsProviderIDAndInitialModelTitle() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AskSessionStore(
            local: StubLocalProviderBackend(providersList: [
                BrowserAskProvider(
                    id: "codex",
                    title: "Codex",
                    symbol: "terminal",
                    models: [
                        BrowserAskModel(
                            id: "gpt-6.3-astra",
                            title: "GPT-6.3 Astra",
                            efforts: [],
                            defaultEffortID: nil,
                            isDefault: true
                        )
                    ],
                    isReady: true
                )
            ]),
            remote: StubRemoteAskBackend(receipts: [:]),
            deviceLink: DeviceLinkSessionStore(bridge: OhmDeviceLinkBridge(), hosting: nil),
            archive: OhmLocalArchive<[BrowserAskThread]>(url: dir.appending(path: "threads.json"))
        )
        await store.refreshProviders()

        let thread = store.startThread()
        store.send("Hello", in: thread.id)
        let turn = try XCTUnwrap(store.thread(thread.id)?.turns.last)
        XCTAssertEqual(turn.providerID, "codex")
        XCTAssertEqual(turn.modelID, "gpt-6.3-astra")
        XCTAssertEqual(turn.modelTitle, "GPT-6.3 Astra")
    }

    func testWorkSummaryGroupsToolsAndScrubsOhmPrefix() {
        XCTAssertNil(OrbitAskWorkSummary.describe(steps: []))

        let mixedSteps: [BrowserAskStep] = [
            BrowserAskStep(id: "1", toolName: "bash"),
            BrowserAskStep(id: "2", toolName: "shell"),
            BrowserAskStep(id: "3", toolName: "run"),
            BrowserAskStep(id: "4", toolName: "exec"),
            BrowserAskStep(id: "5", toolName: "terminal"),
            BrowserAskStep(id: "6", toolName: "workspace_read"),
            BrowserAskStep(id: "7", toolName: "read"),
            BrowserAskStep(id: "8", toolName: "custom_tool"),
        ]
        let mixed = OrbitAskWorkSummary.describe(steps: mixedSteps)
        XCTAssertEqual(mixed?.text, "Ran 5 commands, read 2 files, and performed 1 other action")
        XCTAssertEqual(mixed?.symbol, "hammer")

        XCTAssertEqual(
            OrbitAskWorkSummary.describe(steps: [BrowserAskStep(id: "1", toolName: "bash")]),
            OrbitAskWorkSummary(text: "Ran 1 command", symbol: "terminal")
        )
        XCTAssertEqual(
            OrbitAskWorkSummary.describe(steps: [
                BrowserAskStep(id: "1", toolName: "workspace_read"),
                BrowserAskStep(id: "2", toolName: "read"),
            ]),
            OrbitAskWorkSummary(text: "Read 2 files", symbol: "eye")
        )
        XCTAssertEqual(
            OrbitAskWorkSummary.describe(steps: [BrowserAskStep(id: "1", toolName: "workspace_write")]),
            OrbitAskWorkSummary(text: "Edited 1 file", symbol: "square.and.pencil")
        )
        XCTAssertEqual(
            OrbitAskWorkSummary.describe(steps: [
                BrowserAskStep(id: "1", toolName: "browser_focus"),
                BrowserAskStep(id: "2", toolName: "browser_fetch"),
            ]),
            OrbitAskWorkSummary(text: "Ran 2 browser actions", symbol: "globe")
        )
        XCTAssertEqual(
            OrbitAskWorkSummary.describe(steps: [BrowserAskStep(id: "1", toolName: "custom_thing")]),
            OrbitAskWorkSummary(text: "Performed 1 action", symbol: "wrench")
        )

        XCTAssertEqual(OrbitAskWorkSummary.actionLabel(for: "ohm/browser_focus"), "Focused tab")
        XCTAssertEqual(OrbitAskWorkSummary.actionLabel(for: "browser_fetch"), "Fetched page")
        XCTAssertEqual(OrbitAskWorkSummary.actionLabel(for: "some_custom_op"), "Some custom op")
        XCTAssertNotEqual(OrbitAskWorkSummary.category(for: "thread"), .read)
        XCTAssertNotEqual(OrbitAskWorkSummary.category(for: "extract"), .browser)
        XCTAssertNotEqual(OrbitAskWorkSummary.category(for: "truncate"), .command)
        XCTAssertEqual(OrbitAskWorkSummary.category(for: "thread"), .other)
        XCTAssertEqual(OrbitAskWorkSummary.category(for: "extract"), .other)
        XCTAssertEqual(OrbitAskWorkSummary.category(for: "truncate"), .other)
        XCTAssertNil(
            OrbitAskWorkSummary.scrubbedDetail(
                for: BrowserAskStep(id: "1", toolName: "browser_focus", detail: "ohm/browser_focus")
            )
        )
        XCTAssertEqual(
            OrbitAskWorkSummary.scrubbedDetail(
                for: BrowserAskStep(id: "2", toolName: "browser_focus", detail: "Tab 2")
            ),
            "Tab 2"
        )
    }
}

@MainActor
private final class StubLocalProviderBackend: BrowserAskBackend {
    let providersList: [BrowserAskProvider]

    init(providersList: [BrowserAskProvider]) { self.providersList = providersList }
    func providers() async -> [BrowserAskProvider] { providersList }
    func run(_ _: BrowserAskTurnRequest) -> AsyncStream<BrowserAskEvent> {
        AsyncStream { $0.finish() }
    }
    func stop(threadID _: UUID, turnID _: UUID, remoteSessionID _: UUID?, hostDeviceID _: UUID?) async {}
    func answer(approvalID _: UUID, allowed _: Bool, hostDeviceID _: UUID?) async {}
    func shutdown() async {}
}

@MainActor
private final class StubRemoteAskBackend: BrowserAskBackend {
    var receipts: [UUID: [BrowserAskMemoryReceipt]]?
    var holdNextFetch = false
    private var didStartFetch = false
    private var fetchStarted: CheckedContinuation<Void, Never>?
    private var heldFetch: CheckedContinuation<Void, Never>?

    init(receipts: [UUID: [BrowserAskMemoryReceipt]]?) { self.receipts = receipts }
    func providers() async -> [BrowserAskProvider] { [] }
    func run(_ _: BrowserAskTurnRequest) -> AsyncStream<BrowserAskEvent> {
        AsyncStream { $0.finish() }
    }
    func stop(threadID _: UUID, turnID _: UUID, remoteSessionID _: UUID?, hostDeviceID _: UUID?) async {}
    func answer(approvalID _: UUID, allowed _: Bool, hostDeviceID _: UUID?) async {}

    func waitForFetchStart() async {
        if didStartFetch { return }
        await withCheckedContinuation { fetchStarted = $0 }
    }

    func releaseHeldFetch() {
        heldFetch?.resume()
        heldFetch = nil
    }

    func memoryReceipts(sessionID _: UUID, hostDeviceID _: UUID) async -> [UUID: [BrowserAskMemoryReceipt]]? {
        if holdNextFetch {
            holdNextFetch = false
            didStartFetch = true
            fetchStarted?.resume()
            fetchStarted = nil
            await withCheckedContinuation { heldFetch = $0 }
        }
        return receipts
    }
    func shutdown() async {}
}
