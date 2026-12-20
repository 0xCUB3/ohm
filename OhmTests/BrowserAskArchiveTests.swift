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

    func testWorkSummaryExcludesFailedStepsFromCompletedCounts() {
        XCTAssertNil(OrbitAskWorkSummary.describe(steps: []))

        let failedOnly = OrbitAskWorkSummary.describe(steps: [
            BrowserAskStep(id: "1", toolName: "workspace_write", isFinished: true, isError: true)
        ])
        XCTAssertEqual(failedOnly?.failedCount, 1)

        let mixedWithFailure = OrbitAskWorkSummary.describe(steps: [
            BrowserAskStep(id: "1", toolName: "workspace_write", isFinished: true, isError: true),
            BrowserAskStep(id: "2", toolName: "workspace_read", isFinished: true, isError: false),
        ])
        XCTAssertEqual(mixedWithFailure?.failedCount, 1)
        XCTAssertFalse(mixedWithFailure?.text.lowercased().contains("edited") == true)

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

    @MainActor
    func testHandoffComparesRawProviderIDsAndPreservesModelFamilyNames() {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AskSessionStore(
            local: nil, remote: StubRemoteAskBackend(receipts: [:]),
            deviceLink: DeviceLinkSessionStore(bridge: OhmDeviceLinkBridge(), hosting: nil),
            archive: OhmLocalArchive<[BrowserAskThread]>(url: dir.appending(path: "threads.json"))
        )

        let first = BrowserAskTurn(
            id: UUID(), prompt: "One", reply: "A", state: .done, providerID: "codex", modelID: "gpt-5.2",
            modelTitle: "GPT-5.2")
        let second = BrowserAskTurn(
            id: UUID(), prompt: "Two", reply: "B", state: .done, providerID: "codex-2", modelID: "gpt-5.2",
            modelTitle: "GPT-5.2")
        let sameProvider = BrowserAskTurn(
            id: UUID(), prompt: "Three", reply: "C", state: .done, providerID: "codex", modelID: "gpt-5.2",
            modelTitle: "GPT-5.2")

        XCTAssertNotNil(
            OrbitAskHandoffRow.transition(from: first, to: second, fallbackProviderID: nil, ask: store)
        )
        XCTAssertNil(
            OrbitAskHandoffRow.transition(from: first, to: sameProvider, fallbackProviderID: nil, ask: store)
        )

        let thread = BrowserAskThread(
            id: UUID(), title: "Switch", providerID: "codex-2", modelID: "gpt-5.2", turns: [first]
        )
        XCTAssertNotNil(OrbitAskHandoffRow.pendingTransition(for: thread, ask: store))

        XCTAssertEqual(OrbitAskHandoffRow.conciseModelLabel("GPT-5.2"), "GPT-5.2")
        XCTAssertEqual(OrbitAskHandoffRow.conciseModelLabel("OpenAI GPT-5.2"), "GPT-5.2")
        XCTAssertEqual(OrbitAskHandoffRow.conciseModelLabel("Gemini 3 Pro"), "Gemini 3 Pro")
        XCTAssertEqual(OrbitAskHandoffRow.conciseModelLabel("Google Gemini 3 Pro"), "Gemini 3 Pro")
        XCTAssertEqual(OrbitAskHandoffRow.conciseModelLabel("Anthropic Claude Opus 5.5"), "Claude Opus 5.5")
    }

    @MainActor
    func testStepStartedIsIdempotentAndTerminalEventsSettleUnfinishedSteps() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let backend = StubEventStreamBackend()
        let store = AskSessionStore(
            local: backend,
            remote: StubRemoteAskBackend(receipts: [:]),
            deviceLink: DeviceLinkSessionStore(bridge: OhmDeviceLinkBridge(), hosting: nil),
            archive: OhmLocalArchive<[BrowserAskThread]>(url: dir.appending(path: "threads.json"))
        )

        let thread = store.startThread()
        store.send("Run work", in: thread.id)
        let firstTurnID = try XCTUnwrap(store.thread(thread.id)?.turns.last?.id)
        await backend.waitForRun()
        backend.emit(.stepStarted(id: "call-1", toolName: "workspace_read"))
        backend.emit(.stepDetail(id: "call-1", detail: "README.md"))
        backend.emit(.stepStarted(id: "call-1", toolName: "read"))
        backend.emit(.completed("Done"))
        backend.finishStream()
        await waitUntil { store.thread(thread.id)?.turns.first { $0.id == firstTurnID }?.state == .done }

        let settledDone = try XCTUnwrap(store.thread(thread.id)?.turns.first { $0.id == firstTurnID })
        XCTAssertEqual(settledDone.steps.count, 1)
        XCTAssertEqual(settledDone.steps[0].detail, "README.md")
        XCTAssertTrue(settledDone.steps[0].isFinished)
        XCTAssertFalse(settledDone.steps[0].isError)

        // Failed turn settles unfinished steps as errors.
        store.send("Fail work", in: thread.id)
        let failTurnID = try XCTUnwrap(store.thread(thread.id)?.turns.last?.id)
        await backend.waitForRun()
        backend.emit(.stepStarted(id: "call-fail", toolName: "workspace_write"))
        backend.emit(.failed("boom"))
        backend.finishStream()
        await waitUntil {
            if case .failed = store.thread(thread.id)?.turns.first(where: { $0.id == failTurnID })?.state {
                return true
            }
            return false
        }

        let settledFail = try XCTUnwrap(store.thread(thread.id)?.turns.first { $0.id == failTurnID })
        XCTAssertEqual(settledFail.steps.count, 1)
        XCTAssertTrue(settledFail.steps[0].isFinished)
        XCTAssertTrue(settledFail.steps[0].isError)

        // Steered send marks continuation and settles redirected turn's unfinished step as error.
        store.send("Long run", in: thread.id)
        let originalTurnID = try XCTUnwrap(store.thread(thread.id)?.turns.last?.id)
        await backend.waitForRun()
        backend.emit(.stepStarted(id: "call-run", toolName: "bash"))
        await waitUntil { store.thread(thread.id)?.turns.first { $0.id == originalTurnID }?.steps.count == 1 }
        store.send("Redirect now", in: thread.id)
        let steeredTurn = try XCTUnwrap(store.thread(thread.id)?.turns.last)
        XCTAssertTrue(steeredTurn.isSteered)
        let redirectedTurn = try XCTUnwrap(store.thread(thread.id)?.turns.first { $0.id == originalTurnID })
        XCTAssertFalse(redirectedTurn.isSteered)
        let decodedSteered = try JSONDecoder().decode(BrowserAskTurn.self, from: JSONEncoder().encode(steeredTurn))
        XCTAssertTrue(decodedSteered.isSteered)
        XCTAssertEqual(redirectedTurn.steps.count, 1)
        XCTAssertTrue(redirectedTurn.steps[0].isFinished)
        XCTAssertTrue(redirectedTurn.steps[0].isError)
        await backend.waitForRun()
        backend.finishStream()
    }

    @MainActor
    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<200 {
            if condition() { return }
            await Task.yield()
        }
    }

    @MainActor
    func testResolveApprovalRollsBackOnRemoteFailure() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let approval = BrowserAskApproval(
            id: UUID(), summary: "Submit form", site: "example.com", toolName: "act"
        )
        let backend = StubEventStreamBackend()
        let store = AskSessionStore(
            local: backend,
            remote: StubRemoteAskBackend(receipts: [:]),
            deviceLink: DeviceLinkSessionStore(bridge: OhmDeviceLinkBridge(), hosting: nil),
            archive: OhmLocalArchive<[BrowserAskThread]>(url: dir.appending(path: "threads.json"))
        )

        let thread = store.startThread()
        store.send("Submit", in: thread.id)
        await backend.waitForRun()
        backend.emit(.approval(approval))
        await waitUntil { store.thread(thread.id)?.turns.last?.pendingApprovals == [approval] }

        let failed = await store.resolveApproval(approval.id, allowed: true) { false }
        XCTAssertFalse(failed)
        XCTAssertEqual(store.thread(thread.id)?.turns.last?.pendingApprovals, [approval])
        XCTAssertFalse(store.resolvingApprovalIDs.contains(approval.id))
        XCTAssertNotNil(store.approvalErrorsByID[approval.id])

        let confirmed = await store.resolveApproval(approval.id, allowed: true) { true }
        XCTAssertTrue(confirmed)
        XCTAssertTrue(store.thread(thread.id)?.turns.last?.pendingApprovals.isEmpty == true)
        XCTAssertNil(store.approvalErrorsByID[approval.id])
        backend.finishStream()
    }

    @MainActor
    func testHostTurnPreservesRequestedTurnIDInTurnAndEvents() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let backend = StubEventStreamBackend()
        let store = AskSessionStore(
            local: backend,
            remote: StubRemoteAskBackend(receipts: [:]),
            deviceLink: DeviceLinkSessionStore(bridge: OhmDeviceLinkBridge(), hosting: nil),
            archive: OhmLocalArchive<[BrowserAskThread]>(url: dir.appending(path: "threads.json"))
        )

        var emittedTurnIDs: [UUID] = []
        store.onTurnEvent = { _, turnID, _ in
            emittedTurnIDs.append(turnID)
        }

        let clientTurnID = UUID()
        let hosted = try XCTUnwrap(
            store.hostTurn(
                sessionID: nil,
                prompt: "Hello from iPhone",
                steer: false,
                workspacePath: nil,
                clearWorkspace: false,
                page: nil,
                turnID: clientTurnID
            )
        )
        XCTAssertEqual(hosted.turns.last?.id, clientTurnID)
        // Retrying the same turnID on an existing session must be idempotent and never append a duplicate.
        let retried = try XCTUnwrap(
            store.hostTurn(
                sessionID: hosted.id,
                prompt: "Hello from iPhone",
                steer: false,
                workspacePath: nil,
                clearWorkspace: false,
                page: nil,
                turnID: clientTurnID
            )
        )
        XCTAssertEqual(retried.turns.count, 1)
        XCTAssertEqual(retried.turns.first?.id, clientTurnID)
        await backend.waitForRun()
        backend.emit(.textDelta("Hi"))
        backend.emit(.completed("Hi"))
        backend.finishStream()
        await waitUntil { store.thread(hosted.id)?.turns.last?.state == .done }

        XCTAssertFalse(emittedTurnIDs.isEmpty)
        XCTAssertTrue(emittedTurnIDs.allSatisfy { $0 == clientTurnID })
    }

    @MainActor
    func testDeleteThreadForgetsBackendAndClearsPerThreadState() {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let backend = StubEventStreamBackend()
        let store = AskSessionStore(
            local: backend,
            remote: StubRemoteAskBackend(receipts: [:]),
            deviceLink: DeviceLinkSessionStore(bridge: OhmDeviceLinkBridge(), hosting: nil),
            archive: OhmLocalArchive<[BrowserAskThread]>(url: dir.appending(path: "threads.json"))
        )

        let thread = store.startThread()
        store.setDraft("Unsent prompt", for: thread.id)
        store.setAttachedPage(BrowserAskPageContext(link: nil, title: "Example"), for: thread.id)
        store.setAttachments([BrowserAskAttachment(fileURL: URL(fileURLWithPath: "/tmp/note.txt"))], for: thread.id)
        store.setWorkspace("/tmp/work", for: thread.id)
        store.setWorkspace(nil, for: thread.id)

        store.deleteThread(thread.id)

        XCTAssertNil(store.thread(thread.id))
        XCTAssertEqual(store.draft(for: thread.id), "")
        XCTAssertNil(store.attachedPage(for: thread.id))
        XCTAssertTrue(store.attachments(for: thread.id).isEmpty)
        XCTAssertEqual(backend.forgottenThreadIDs, [thread.id])
    }
}

@MainActor
private final class StubEventStreamBackend: BrowserAskBackend {
    private var continuation: AsyncStream<BrowserAskEvent>.Continuation?
    private var runCount = 0
    private var consumedRuns = 0
    private var runWaiter: CheckedContinuation<Void, Never>?
    private(set) var forgottenThreadIDs: [UUID] = []

    func providers() async -> [BrowserAskProvider] { [] }
    func run(_ _: BrowserAskTurnRequest) -> AsyncStream<BrowserAskEvent> {
        AsyncStream { continuation in
            self.continuation = continuation
            self.runCount += 1
            if let waiter = self.runWaiter {
                self.runWaiter = nil
                self.consumedRuns = self.runCount
                waiter.resume()
            }
        }
    }
    func waitForRun() async {
        if runCount > consumedRuns {
            consumedRuns = runCount
            return
        }
        await withCheckedContinuation { runWaiter = $0 }
    }
    func emit(_ event: BrowserAskEvent) {
        continuation?.yield(event)
    }
    func finishStream() {
        continuation?.finish()
        continuation = nil
    }
    func stop(threadID _: UUID, turnID _: UUID, remoteSessionID _: UUID?, hostDeviceID _: UUID?) async {}
    func answer(approvalID _: UUID, allowed _: Bool, hostDeviceID _: UUID?) async -> Bool { true }
    func forget(threadID: UUID) { forgottenThreadIDs.append(threadID) }
    func shutdown() async {}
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
    func answer(approvalID _: UUID, allowed _: Bool, hostDeviceID _: UUID?) async -> Bool { true }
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
    func answer(approvalID _: UUID, allowed _: Bool, hostDeviceID _: UUID?) async -> Bool { true }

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
