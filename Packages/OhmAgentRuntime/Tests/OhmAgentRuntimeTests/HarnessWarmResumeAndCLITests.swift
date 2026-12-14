import Darwin
import Foundation
import Testing
@testable import OhmAgentRuntime

/// A stdio ACP agent (python) that answers initialize, session/new and session/prompt, so warm-session reuse
/// runs against a real subprocess.
struct MockACPAgent {
    let directory: URL
    let script: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-acp-warm-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        script = directory.appendingPathComponent("mock-acp.py")
        try """
        #!/usr/bin/env python3
        import json, sys
        for raw in sys.stdin:
            raw = raw.strip()
            if not raw:
                continue
            req = json.loads(raw)
            rid = req.get("id")
            method = req.get("method")
            if method == "initialize":
                print(json.dumps({"jsonrpc": "2.0", "id": rid, "result": {"protocolVersion": 1}}), flush=True)
            elif method == "session/new":
                print(json.dumps({"jsonrpc": "2.0", "id": rid, "result": {"sessionId": "warm-sess-1", "configOptions": [{"category": "model", "currentValue": "pi/first"}]}}), flush=True)
            elif method == "session/set_model":
                result = {"error": {"code": -32602, "message": "unknown model"}} if req["params"]["modelId"] == "missing" else {"result": {}}
                print(json.dumps({"jsonrpc": "2.0", "id": rid, **result}), flush=True)
            elif method == "session/prompt":
                text = req["params"]["prompt"][0]["text"]
                print(json.dumps({"jsonrpc": "2.0", "method": "session/update", "params": {"update": {"sessionUpdate": "agent_message_chunk", "content": {"text": f"Echo({rid}): {text}"}}}}), flush=True)
                print(json.dumps({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "end_turn"}}), flush=True)
        """.write(to: script, atomically: true, encoding: .utf8)
        chmod(script.path, 0o755)
    }

    func makeHarness() -> ACPHarness {
        ACPHarness(executablePath: "/usr/bin/python3", arguments: [script.path], displayName: "MockACP", idleTimeoutSeconds: 10.0)
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}

private actor CompletingStoppableTransport: HarnessTransport {
    nonisolated let kind: HarnessKind = .claudeCode
    private(set) var stopCount = 0

    func start(request: HarnessRequest) async -> AsyncStream<HarnessEvent> {
        AsyncStream { continuation in
            continuation.yield(.completed(finalText: "done"))
            continuation.finish()
        }
    }

    func stop() async {
        stopCount += 1
    }
}

@Suite("HarnessSupervisor finishChild and warm-session preservation")
struct HarnessSupervisorFinishChildTests {
    @Test("finishChild frees exactly one lifecycle slot and never stops the transport")
    func finishChildFreesSlotWithoutStopping() async {
        let supervisor = HarnessSupervisor(maxChildren: 1)
        let transport = MockStoppableHarnessTransport()
        let childID = UUID()

        #expect(await supervisor.spawnChild(id: childID, transport: transport))
        #expect(await supervisor.spawnChild() == false)
        #expect(await supervisor.lifecycleGate.activeChildren == 1)

        await supervisor.finishChild(id: childID)
        #expect(await supervisor.lifecycleGate.activeChildren == 0)
        #expect(await transport.stopCount == 0)

        // The freed slot is reusable, and a finished child is no longer owned: a later kill switch must not
        // reach a transport whose caller may have parked a warm session on it.
        let nextID = UUID()
        #expect(await supervisor.spawnChild(id: nextID))
        await supervisor.finishChild(id: nextID)
        await supervisor.forceKillAll()
        #expect(await transport.stopCount == 0)

        // Finishing with nothing active never drives the count negative.
        await supervisor.finishChild(id: UUID())
        #expect(await supervisor.lifecycleGate.activeChildren == 0)
    }

    @Test("runSupervised ends the child without stopping its transport, then idle-reaps")
    func runSupervisedDoesNotStopTransport() async throws {
        let router = IntelligenceRouter(maxChildren: 1)
        let transport = CompletingStoppableTransport()
        _ = try await router.runSupervised(transport: transport, request: HarnessRequest(prompt: "hi"))
        #expect(await transport.stopCount == 0)
        let gate = await router.lifecycleGateState()
        #expect(gate.activeChildren == 0)
        #expect(gate.pendingTasks == 0)
        #expect(gate.reaped)
        // The single slot was released, so a second supervised turn still runs.
        _ = try await router.runSupervised(transport: transport, request: HarnessRequest(prompt: "again"))
        #expect(await transport.stopCount == 0)
    }

    @Test("A warm ACP switch can return to its initial model and rejects invalid choices before prompting")
    func warmModelSelection() async throws {
        let agent = try MockACPAgent()
        defer { agent.remove() }
        let harness = agent.makeHarness()
        var resolved: [String] = []
        var completed = 0
        var failed = 0
        for model in ["pi/second", "default", "missing"] {
            let request = HarnessRequest(prompt: "test", model: model, persistSession: true)
            for await event in await harness.start(request: request) {
                if case .modelResolved(let id) = event { resolved.append(id) }
                if case .completed = event { completed += 1 }
                if case .failed = event { failed += 1 }
            }
        }
        await harness.stop()
        #expect(resolved == ["pi/second", "pi/first"])
        #expect(completed == 2)
        #expect(failed == 1)
    }

    @Test("A warm ACP agent survives supervised turns and is reused without respawning")
    func warmACPSurvivesSupervisedTurns() async throws {
        let mockACP = try MockACPAgent()
        defer { mockACP.remove() }
        let harness = mockACP.makeHarness()
        let router = IntelligenceRouter(maxChildren: 1)

        let texts = TextCollector()
        for prompt in ["Turn one", "Turn two", "Turn three"] {
            _ = try await router.runSupervised(
                transport: harness,
                request: HarnessRequest(prompt: prompt, persistSession: true)
            ) { event in
                if case .completed(let text) = event { await texts.append(text) }
            }
        }
        let finals = await texts.values
        #expect(finals.count == 3)
        #expect(finals.last?.contains("Turn three") == true)
        // Turns two and three reused the parked process; a stop() in finishChild would make this 0.
        #expect(await harness.warmSessionReuseCount == 2)
        await harness.stop()
    }
}

private actor TextCollector {
    private(set) var values: [String] = []
    func append(_ value: String) { values.append(value) }
}

@Suite("WrappedSessionBook warm resume, reset, Private Space clamp and per-key failure")
struct WrappedSessionBookTests {
    private let spaceA = UUID()
    private let spaceB = UUID()
    private let cwd = URL(fileURLWithPath: "/tmp/work")

    private func key(_ space: UUID, _ harness: HarnessKind) -> String {
        WrappedSessionBook.scopeKey(spaceID: space, harness: harness, permissionMode: .guardMode, workingDirectory: cwd)
    }

    private func idleACP() -> ACPHarness {
        ACPHarness(executablePath: "/usr/bin/true", arguments: [], displayName: "Idle")
    }

    @Test("Claude resumes only after a successful turn, Codex keeps its thread, ACP stays warm per key")
    func multiTurnPreservation() {
        var book = WrappedSessionBook()
        let claudeKey = key(spaceA, .claudeCode)

        let first = book.claudeTurn(key: claudeKey, allowReuse: true)
        #expect(first.resumeID == nil)
        book.recordSuccess(key: claudeKey, harness: .claudeCode, codexThread: nil, allowReuse: true, generation: book.generation)
        let second = book.claudeTurn(key: claudeKey, allowReuse: true)
        #expect(second.sessionID == first.sessionID)
        #expect(second.resumeID == first.sessionID.uuidString)
        #expect(book.claudeTurn(key: claudeKey, allowReuse: true).resumeID == first.sessionID.uuidString)

        let codexKey = key(spaceA, .codex)
        #expect(book.codexThread(key: codexKey, allowReuse: true) == nil)
        let thread = WrappedSessionBook.CodexThread(id: "thread-1", usage: CodexThreadUsage(inputTokens: 900, outputTokens: 40))
        book.recordSuccess(key: codexKey, harness: .codex, codexThread: thread, allowReuse: true, generation: book.generation)
        #expect(book.codexThread(key: codexKey, allowReuse: true) == thread)

        let acpKey = WrappedSessionBook.acpKey(executablePath: "/bin/agy", arguments: ["acp"], scopeKey: key(spaceA, .acp))
        let agent = idleACP()
        let cold = book.takeWarmACP(acpKey: acpKey, allowReuse: true)
        #expect(cold.reuse == nil && cold.evicted == nil)
        book.keepWarmACP(agent, acpKey: acpKey, allowReuse: true)
        let again = book.takeWarmACP(acpKey: acpKey, allowReuse: true)
        #expect(again.reuse === agent)
        #expect(again.evicted == nil)

        // A different agent or scope evicts the kept one so the caller can stop it.
        let otherKey = WrappedSessionBook.acpKey(executablePath: "/bin/opencode", arguments: ["acp"], scopeKey: key(spaceA, .acp))
        let switched = book.takeWarmACP(acpKey: otherKey, allowReuse: true)
        #expect(switched.reuse == nil)
        #expect(switched.evicted === agent)
        #expect(book.warmACP == nil)
    }

    @Test("Private Space and ephemeral turns store nothing and reuse nothing")
    func privateSpaceZeroReuse() {
        var book = WrappedSessionBook()
        let claudeKey = key(spaceA, .claudeCode)

        let privateTurn = book.claudeTurn(key: claudeKey, allowReuse: false)
        #expect(privateTurn.resumeID == nil)
        book.recordSuccess(key: claudeKey, harness: .claudeCode, codexThread: nil, allowReuse: false, generation: book.generation)
        #expect(book.claudeTurn(key: claudeKey, allowReuse: true).resumeID == nil)
        #expect(book.claudeTurn(key: claudeKey, allowReuse: false).resumeID == nil)

        // A thread saved in a normal turn is never handed to a Private turn under the same key.
        let codexKey = key(spaceA, .codex)
        book.recordSuccess(key: codexKey, harness: .codex, codexThread: .init(id: "t", usage: nil), allowReuse: false, generation: book.generation)
        #expect(book.codexThread(key: codexKey, allowReuse: true) == nil)
        book.recordSuccess(key: codexKey, harness: .codex, codexThread: .init(id: "t", usage: nil), allowReuse: true, generation: book.generation)
        #expect(book.codexThread(key: codexKey, allowReuse: false) == nil)

        // A Private turn never reuses a warm ACP agent; it evicts it, and never parks its own.
        let acpKey = WrappedSessionBook.acpKey(executablePath: "/bin/agy", arguments: [], scopeKey: key(spaceA, .acp))
        let agent = idleACP()
        book.keepWarmACP(agent, acpKey: acpKey, allowReuse: true)
        let privateTake = book.takeWarmACP(acpKey: acpKey, allowReuse: false)
        #expect(privateTake.reuse == nil)
        #expect(privateTake.evicted === agent)
        book.keepWarmACP(idleACP(), acpKey: acpKey, allowReuse: false)
        #expect(book.warmACP == nil)

        // The request layer clamps too: Private Space strips resume and persistence whatever the caller asks.
        let request = HarnessRequest(
            prompt: "secret",
            policyContext: AgentPolicyContext(isPrivateSpace: true),
            resumeSessionID: "sess-1",
            persistSession: true
        )
        #expect(request.resumeSessionID == nil)
        #expect(request.persistSession == false)
    }

    @Test("A failed turn forgets only its own key; reset forgets everything and hands back the warm agent")
    func errorClearsOnlyFailingKey() {
        var book = WrappedSessionBook()
        let claudeA = key(spaceA, .claudeCode)
        let claudeB = key(spaceB, .claudeCode)
        let codexA = key(spaceA, .codex)
        let acpKeyA = WrappedSessionBook.acpKey(executablePath: "/bin/agy", arguments: [], scopeKey: key(spaceA, .acp))
        let agent = idleACP()

        let sessionA = book.claudeTurn(key: claudeA, allowReuse: true).sessionID
        let sessionB = book.claudeTurn(key: claudeB, allowReuse: true).sessionID
        book.recordSuccess(key: claudeA, harness: .claudeCode, codexThread: nil, allowReuse: true, generation: book.generation)
        book.recordSuccess(key: claudeB, harness: .claudeCode, codexThread: nil, allowReuse: true, generation: book.generation)
        book.recordSuccess(key: codexA, harness: .codex, codexThread: .init(id: "thread-A", usage: nil), allowReuse: true, generation: book.generation)
        book.keepWarmACP(agent, acpKey: acpKeyA, allowReuse: true)

        // Claude in Space A fails: only that conversation restarts.
        #expect(book.forget(key: claudeA, acpKey: WrappedSessionBook.acpKey(executablePath: "", arguments: [], scopeKey: claudeA), generation: book.generation) == nil)
        let retryA = book.claudeTurn(key: claudeA, allowReuse: true)
        #expect(retryA.resumeID == nil)
        #expect(retryA.sessionID != sessionA)
        #expect(book.claudeTurn(key: claudeB, allowReuse: true).resumeID == sessionB.uuidString)
        #expect(book.codexThread(key: codexA, allowReuse: true)?.id == "thread-A")
        #expect(book.warmACP?.transport === agent)

        // The ACP turn fails: its warm agent comes back to be stopped; Claude B still resumes.
        #expect(book.forget(key: key(spaceA, .acp), acpKey: acpKeyA, generation: book.generation) === agent)
        #expect(book.warmACP == nil)
        #expect(book.claudeTurn(key: claudeB, allowReuse: true).resumeID == sessionB.uuidString)

        // New Chat / Stop / Private Space entry forgets every conversation.
        book.keepWarmACP(agent, acpKey: acpKeyA, allowReuse: true)
        #expect(book.reset() === agent)
        #expect(book.claudeTurn(key: claudeB, allowReuse: true).resumeID == nil)
        #expect(book.codexThread(key: codexA, allowReuse: true) == nil)
        #expect(book.warmACP == nil)
        #expect(book.reset() == nil)
    }

    @Test("A turn still running when Stop or New Chat resets the book records nothing afterwards")
    func lateTurnAfterResetIsIgnored() {
        var book = WrappedSessionBook()
        let codexKey = key(spaceA, .codex)
        let claudeKey = key(spaceA, .claudeCode)
        let acpKey = WrappedSessionBook.acpKey(executablePath: "/bin/agy", arguments: [], scopeKey: key(spaceA, .acp))
        _ = book.claudeTurn(key: claudeKey, allowReuse: true)
        let turnGeneration = book.generation

        _ = book.reset() // New Chat while the turn is in flight
        book.recordSuccess(key: codexKey, harness: .codex, codexThread: .init(id: "old", usage: nil), allowReuse: true, generation: turnGeneration)
        book.recordSuccess(key: claudeKey, harness: .claudeCode, codexThread: nil, allowReuse: true, generation: turnGeneration)
        #expect(book.codexThread(key: codexKey, allowReuse: true) == nil)
        #expect(book.claudeTurn(key: claudeKey, allowReuse: true).resumeID == nil)

        // Nor can its late failure evict the agent the next conversation started.
        let next = idleACP()
        book.keepWarmACP(next, acpKey: acpKey, allowReuse: true)
        #expect(book.forget(key: key(spaceA, .acp), acpKey: acpKey, generation: turnGeneration) == nil)
        #expect(book.warmACP?.transport === next)
    }

    @Test("Scope keys separate Space, harness, permission mode and working directory")
    func scopeKeysAreDistinct() {
        let base = WrappedSessionBook.scopeKey(spaceID: spaceA, harness: .claudeCode, permissionMode: .guardMode, workingDirectory: cwd)
        let variants = [
            WrappedSessionBook.scopeKey(spaceID: spaceB, harness: .claudeCode, permissionMode: .guardMode, workingDirectory: cwd),
            WrappedSessionBook.scopeKey(spaceID: spaceA, harness: .codex, permissionMode: .guardMode, workingDirectory: cwd),
            WrappedSessionBook.scopeKey(spaceID: spaceA, harness: .claudeCode, permissionMode: .fullAccess, workingDirectory: cwd),
            WrappedSessionBook.scopeKey(spaceID: spaceA, harness: .claudeCode, permissionMode: .guardMode, workingDirectory: nil),
            WrappedSessionBook.scopeKey(spaceID: nil, harness: .claudeCode, permissionMode: .guardMode, workingDirectory: cwd)
        ]
        #expect(Set(variants + [base]).count == 6)
    }
}

@Suite("OhmContextLayer multi-tab @-mention attachments")
struct OhmContextLayerMultiTabTests {
    private func tab(_ title: String, _ url: String, active: Bool = false, isPrivate: Bool = false) -> AgentTabSummary {
        AgentTabSummary(id: UUID(), title: title, urlString: url, isPrivate: isPrivate, isActive: active)
    }

    private func occurrences(of needle: String, in haystack: String) -> Int {
        haystack.components(separatedBy: needle).count - 1
    }

    @Test("Comparing 3 tabs lists each title, URL and id once, caps the snapshot, and refuses Private tabs")
    func compareThreeTabsCompactly() async {
        let pr = tab("Pull Request #42 · acme/ohm", "https://github.com/acme/ohm/pull/42", active: true)
        let mdn = tab("Array.prototype.sort() - MDN", "https://developer.mozilla.org/en-US/docs/Web/JavaScript/Reference/Global_Objects/Array/sort")
        let apple = tab("sort(by:) | Apple Developer", "https://developer.apple.com/documentation/swift/array/sort(by:)")
        let secret = tab("Bank statement", "https://bank.example.com/statements/2026-11", isPrivate: true)
        let hugeTree = (0..<4000).map { "[e\($0)] button \"Row \($0)\"" }.joined(separator: "\n")
        let snapshot = AgentSnapshotResult(tree: hugeTree, diff: "", generation: 7, url: pr.urlString, title: pr.title, refsCount: 4000)

        let baseline = await OhmContextLayer.buildSystemPrompt(prompt: "Compare these")
        let prompt = await OhmContextLayer.buildSystemPrompt(
            prompt: "Compare these",
            activeTab: pr,
            attachedTabs: [pr, mdn, secret, apple],
            initialSnapshot: snapshot
        )

        #expect(prompt.contains("- Active tab title: \(pr.title)"))
        #expect(prompt.contains("- Active tab URL: \(pr.urlString)"))
        #expect(prompt.contains("- Attached tabs (3 total):"))
        for other in [mdn, apple] {
            #expect(prompt.contains("  - \(other.title) (\(other.urlString)) [id: \(other.id.uuidString)]"))
            #expect(occurrences(of: other.urlString, in: prompt) == 1)
        }
        // The active tab is not repeated in the attached list.
        #expect(!prompt.contains("[id: \(pr.id.uuidString)]"))

        // Private tabs never reach the prompt, even when @-mentioned alongside normal tabs.
        #expect(!prompt.contains(secret.title))
        #expect(!prompt.contains(secret.urlString))
        #expect(!prompt.contains(secret.id.uuidString))

        // Only the active tab carries a live snapshot, capped at 7000 characters; attached tabs stay one line each.
        #expect(prompt.contains("## Active Tab Live Snapshot (gen 7, 4000 refs)"))
        #expect(prompt.contains("… (truncated)"))
        #expect(!prompt.contains("[e3999]"))
        #expect(prompt.count - baseline.count < 7000 + 1500)
    }

    @Test("Attached-tab count matches the tabs actually attached when the active tab was not @-mentioned")
    func attachedCountExcludesUnattachedActiveTab() async {
        let active = tab("Inbox", "https://mail.example.com", active: true)
        let first = tab("Spec A", "https://example.com/a")
        let second = tab("Spec B", "https://example.com/b")
        let prompt = await OhmContextLayer.buildSystemPrompt(prompt: "Diff A and B", activeTab: active, attachedTabs: [first, second])
        #expect(prompt.contains("- Attached tabs (2 total):"))
        #expect(prompt.contains("Spec A (https://example.com/a)"))
        #expect(prompt.contains("Spec B (https://example.com/b)"))
    }

    @Test("A Private Space or Private active tab drops every attached tab and the snapshot")
    func privateSpaceRefusesAllTabs() async {
        let pr = tab("Pull Request #42", "https://github.com/acme/ohm/pull/42", active: true)
        let docs = tab("Docs", "https://developer.apple.com")
        let snapshot = AgentSnapshotResult(tree: "[e1] button \"Merge\"", diff: "", generation: 1, url: pr.urlString, title: pr.title, refsCount: 1)

        let privateSpace = await OhmContextLayer.buildSystemPrompt(
            prompt: "Compare", activeTab: pr, attachedTabs: [pr, docs], isPrivateSpace: true, initialSnapshot: snapshot
        )
        let privateActive = await OhmContextLayer.buildSystemPrompt(
            prompt: "Compare",
            activeTab: tab("Private tab", "https://private.example.com", active: true, isPrivate: true),
            attachedTabs: [docs],
            initialSnapshot: snapshot
        )
        for prompt in [privateSpace, privateActive] {
            #expect(prompt.contains("Private Space is active"))
            #expect(!prompt.contains("Browser Context"))
            #expect(!prompt.contains("developer.apple.com"))
            #expect(!prompt.contains("github.com/acme"))
            #expect(!prompt.contains("private.example.com"))
            #expect(!prompt.contains("Live Snapshot"))
        }
    }
}

@Suite("ohm CLI routing, error text and live-app client")
struct OhmCLIErgonomicsTests {
    @Test("--help anywhere shows help instead of launching an agent turn")
    func helpNeverRunsAPrompt() {
        #expect(OhmCLIArgParser.routeTopLevel(["--help"]) == .help(nil))
        #expect(OhmCLIArgParser.routeTopLevel(["-h"]) == .help(nil))
        #expect(OhmCLIArgParser.routeTopLevel(["help"]) == .help(nil))
        #expect(OhmCLIArgParser.routeTopLevel(["help", "session"]) == .help("session"))
        #expect(OhmCLIArgParser.routeTopLevel(["exec", "--help"]) == .help("exec"))
        #expect(OhmCLIArgParser.routeTopLevel(["session", "list", "-h"]) == .help("session"))
        #expect(OhmCLIArgParser.routeTopLevel(["frobnicate", "--help"]) == .help(nil))
        #expect(OhmCLIArgParser.routeTopLevel(["explain", "git", "--help"]) == .help(nil))
        // A quoted prompt that mentions --help is still a prompt.
        #expect(OhmCLIArgParser.routeTopLevel(["what does --help do"]) == .execPrompt(["what does --help do"]))
    }

    @Test("Unknown leading flags are usage errors; exec flags still route to a prompt")
    func unknownOptionsAreRejected() {
        #expect(OhmCLIArgParser.routeTopLevel(["--version"]) == .unknownOption("--version"))
        #expect(OhmCLIArgParser.routeTopLevel(["-v"]) == .unknownOption("-v"))
        #expect(OhmCLIArgParser.routeTopLevel(["--harness", "claude", "hi"]) == .execPrompt(["--harness", "claude", "hi"]))
        #expect(OhmCLIArgParser.routeTopLevel(["--json", "hi"]) == .execPrompt(["--json", "hi"]))
        for command in ["status", "tabs", "open", "repl", "mcp"] {
            #expect(OhmCLIArgParser.routeTopLevel([command]) == .subcommand(command, []))
        }
    }

    @Test("--socket/--nonce are hoisted from anywhere and never reach an agent prompt")
    func liveTargetIsHoisted() throws {
        let copied = ["--socket", "/tmp/ohm.sock", "--nonce", "s3cr3t-key", "tabs", "--json"]
        let (target, rest) = OhmCLIArgParser.extractLiveTarget(copied)
        #expect(target == OhmLiveTarget(socketPath: "/tmp/ohm.sock", nonce: "s3cr3t-key"))
        #expect(rest == ["tabs", "--json"])

        let (_, promptArgs) = OhmCLIArgParser.extractLiveTarget(["Summarize", "--nonce", "s3cr3t-key", "this"])
        let opts = try OhmCLIArgParser.parseExec(promptArgs)
        #expect(opts.prompt == "Summarize this")
        #expect(!opts.prompt.contains("s3cr3t"))

        // The bare command Connect Terminal Tools copies checks status in a terminal and serves MCP for a client.
        let (bareTarget, bareRest) = OhmCLIArgParser.extractLiveTarget(["--socket", "/tmp/ohm.sock", "--nonce", "k"])
        #expect(bareRest.isEmpty)
        #expect(OhmCLIArgParser.routeTopLevel(bareRest, liveTargetGiven: bareTarget.isSpecified, stdinIsTTY: true) == .subcommand("status", []))
        #expect(OhmCLIArgParser.routeTopLevel(bareRest, liveTargetGiven: bareTarget.isSpecified, stdinIsTTY: false) == .subcommand("mcp", []))
        #expect(OhmCLIArgParser.routeTopLevel([]) == .usage)
    }

    @Test("A live-target flag missing its value is reported and never swallows the session key")
    func danglingLiveTargetFlag() {
        let (target, rest) = OhmCLIArgParser.extractLiveTarget(["--socket", "--nonce", "s3cr3t-key", "tabs"])
        #expect(target == OhmLiveTarget(nonce: "s3cr3t-key"))
        #expect(rest == ["--socket", "tabs"])
        #expect(OhmCLIArgParser.routeTopLevel(rest) == .missingValue("--socket"))
        #expect(OhmCLIArgParser.routeTopLevel(OhmCLIArgParser.extractLiveTarget(["--nonce"]).rest) == .missingValue("--nonce"))
        #expect(OhmCLIArgParser.routeTopLevel(OhmCLIArgParser.extractLiveTarget(["tabs", "--socket"]).rest) == .missingValue("--socket"))
    }

    @Test("OHM_MCP_SOCKET/OHM_MCP_NONCE target the live app; flags win; nothing set means the default socket")
    func liveClientEnvironment() {
        let env = ["OHM_MCP_SOCKET": "/tmp/env.sock", "OHM_MCP_NONCE": "env-key"]
        let fromEnv = OhmLiveClient(environment: env)
        #expect(fromEnv.socketPath == "/tmp/env.sock")
        #expect(fromEnv.nonce == "env-key")
        #expect(fromEnv.socketIsExplicit && fromEnv.isTargeted)

        let fromFlags = OhmLiveClient(target: OhmLiveTarget(socketPath: "/tmp/flag.sock", nonce: "flag-key"), environment: env)
        #expect(fromFlags.socketPath == "/tmp/flag.sock")
        #expect(fromFlags.nonce == "flag-key")

        let nothing = OhmLiveClient(environment: ["OHM_MCP_SOCKET": ""])
        #expect(nothing.socketPath == OhmUnixMCPServer.defaultSocketURL.path)
        #expect(!nothing.socketIsExplicit && !nothing.isTargeted)
        #expect(OhmLiveClient(environment: ["OHM_MCP_NONCE": "k"]).isTargeted)
    }

    @Test("ohm open accepts bare hosts and rejects non-web input")
    func openURLNormalization() {
        #expect(OhmCLIArgParser.normalizedOpenURL("example.com/docs")?.absoluteString == "https://example.com/docs")
        #expect(OhmCLIArgParser.normalizedOpenURL("http://localhost:3000")?.absoluteString == "http://localhost:3000")
        // Loopback dev servers rarely speak TLS.
        #expect(OhmCLIArgParser.normalizedOpenURL("localhost:3000/a")?.absoluteString == "http://localhost:3000/a")
        #expect(OhmCLIArgParser.normalizedOpenURL("127.0.0.1:8000")?.absoluteString == "http://127.0.0.1:8000")
        #expect(OhmCLIArgParser.normalizedOpenURL("app.localhost")?.absoluteString == "http://app.localhost")
        #expect(OhmCLIArgParser.normalizedOpenURL("localhost.example.com")?.absoluteString == "https://localhost.example.com")
        #expect(OhmCLIArgParser.normalizedOpenURL("ftp://example.com") == nil)
        #expect(OhmCLIArgParser.normalizedOpenURL("file:///etc/passwd") == nil)
        #expect(OhmCLIArgParser.normalizedOpenURL("not a url") == nil)
        #expect(OhmCLIArgParser.routeTopLevel(["https://example.com/a"]) == .openURL(URL(string: "https://example.com/a")!))
    }

    @Test("CLI-facing errors read as sentences, not Swift enum dumps")
    func errorDescriptionsArePlain() {
        let messages = [
            "\(AgentSessionRegistryError.invalidInput("Invalid --harness 'claud' (expected auto|local|claude|codex|acp|lite)"))",
            "\(IntelligenceRoutingError.localOnlyBlocked(.claudeCode))",
            "\(IntelligenceRoutingError.noHarnessAvailable(keepOnThisMac: false))",
            "\(IntelligenceRoutingError.noHarnessAvailable(keepOnThisMac: true))",
            "\(IntelligenceRoutingError.preferredUnavailable(.codex))",
            "\(OhmLiveClientError.notRunning)",
            "\(OhmLiveClientError.needsSessionKey)"
        ]
        for message in messages {
            #expect(!message.contains("invalidInput("))
            #expect(!message.contains("Blocked("))
            #expect(!message.contains("keepOnThisMac:"))
            #expect(!message.contains("errno"))
        }
        #expect(messages[0] == "Invalid --harness 'claud' (expected auto|local|claude|codex|acp|lite)")
        #expect(messages[1].hasPrefix("Claude Code runs in the cloud"))

        let bare = #"{"error":"invalidArguments(\"Browser bridge unavailable\")"}"#
        #expect("\(OhmJSREPLError.bridgeFailed(bare))" == "Browser bridge unavailable")
        #expect(OhmLiveClient.toolErrorMessage(#"{"error":"privateSpaceReadBlocked"}"#) == "privateSpaceReadBlocked")
        // Structured payloads (human takeover) keep every field for the agent.
        let structured = #"{"error":"humanDriving","nextStep":"Hand Back","paused":true}"#
        #expect("\(OhmJSREPLError.bridgeFailed(structured))" == structured)
        #expect(OhmLiveClient.plainMessage("Plain sentence (with detail)") == "Plain sentence (with detail)")
    }

    @Test("Live client: not running, missing or wrong session key, ping, tabs and tool errors against a real socket")
    func liveClientAgainstRealServer() async throws {
        let missing = OhmLiveClient(target: OhmLiveTarget(socketPath: "/tmp/ohm-missing-\(UUID().uuidString.prefix(8)).sock", nonce: "x"))
        #expect(throws: OhmLiveClientError.notRunning) { try missing.ping() }

        let dir = URL(fileURLWithPath: "/tmp/ohm-live-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let socketURL = dir.appendingPathComponent("ohm.sock")
        let server = OhmUnixMCPServer(
            socketURL: socketURL,
            dispatcher: AgentToolDispatcher(bridge: MockBrowserBridge()),
            requireNonceHandshake: true
        )
        try await server.start()
        let nonce = await server.sessionNonce

        let noKey = OhmLiveClient(target: OhmLiveTarget(socketPath: socketURL.path, nonce: ""))
        #expect(throws: OhmLiveClientError.needsSessionKey) { try noKey.callTool("browser_tabs") }
        let wrongKey = OhmLiveClient(target: OhmLiveTarget(socketPath: socketURL.path, nonce: String(repeating: "0", count: 64)))
        #expect(throws: OhmLiveClientError.rejectedSessionKey) { try wrongKey.ping() }

        let client = OhmLiveClient(target: OhmLiveTarget(socketPath: socketURL.path, nonce: nonce))
        try client.ping()
        let tabs = try JSONDecoder().decode([AgentTabSummary].self, from: Data(try client.callTool("browser_tabs").utf8))
        #expect(tabs.map(\.title) == ["Acme Shop"])
        await server.stop()

        // A bridge-less dispatcher surfaces the tool's plain message, not a JSON-wrapped enum.
        let bareSocket = dir.appendingPathComponent("bare.sock")
        let bareServer = OhmUnixMCPServer(socketURL: bareSocket, dispatcher: AgentToolDispatcher(), requireNonceHandshake: true)
        try await bareServer.start()
        let bareClient = OhmLiveClient(target: OhmLiveTarget(socketPath: bareSocket.path, nonce: await bareServer.sessionNonce))
        #expect(throws: OhmLiveClientError.toolFailed("Browser bridge unavailable")) { try bareClient.callTool("browser_tabs") }
        await bareServer.stop()
    }
}
