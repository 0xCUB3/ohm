import Darwin
import Foundation
import Synchronization
import Testing

@testable import OhmAgentRuntime

private actor SlowListTabsBridge: StubOhmBrowserBridge {
    private let delay: Duration
    private let startedCounter = Mutex(0)
    private let activeCounter = Mutex(0)
    private let maxActiveCounter = Mutex(0)
    private let events = Mutex<[String]>([])
    private var cancelledCount = 0

    init(delay: Duration = .milliseconds(150)) {
        self.delay = delay
    }

    var maxActive: Int { maxActiveCounter.withLock { $0 } }
    var recordedEvents: [String] { events.withLock { $0 } }
    var cancellations: Int { cancelledCount }

    func listTabs(includePrivate: Bool) async -> [AgentTabSummary] {
        let index = startedCounter.withLock { value -> Int in
            value += 1
            return value
        }
        let active = activeCounter.withLock { value -> Int in
            value += 1
            return value
        }
        maxActiveCounter.withLock { value in
            if active > value { value = active }
        }
        events.withLock { $0.append("start-\(index)") }
        defer {
            activeCounter.withLock { $0 -= 1 }
            events.withLock { $0.append("end-\(index)") }
        }
        do {
            try await Task.sleep(for: delay)
        } catch {
            cancelledCount += 1
            return []
        }
        return [
            AgentTabSummary(
                id: UUID(),
                title: "Tab \(index)",
                urlString: "https://example.com/\(index)",
                isPrivate: false,
                isActive: true,
                engine: .webkit
            )
        ]
    }

}

@Suite("Agent runtime hardening regressions")
struct AgentRuntimeHardeningTests {
    // MARK: - Claude Guard Mode

    @Test("Claude makeMCPConfig fails closed when socket path is empty or writer throws")
    func claudeMCPConfigFailsClosed() {
        let emptySocketRequest = HarnessRequest(
            prompt: "hi",
            permissionMode: .guardMode,
            mcpSocketPath: ""
        )
        #expect(throws: (any Error).self) {
            try ClaudeCodeHarness.makeMCPConfig(
                ohmPath: "ohm",
                baseMCPArgs: ["mcp"],
                request: emptySocketRequest
            )
        }

        let socketRequest = HarnessRequest(
            prompt: "hi",
            permissionMode: .guardMode,
            mcpSocketPath: "/tmp/ohm-test.sock"
        )
        struct ConfigFailure: Error {}
        #expect(throws: ConfigFailure.self) {
            try ClaudeCodeHarness.makeMCPConfig(
                ohmPath: "ohm",
                baseMCPArgs: ["mcp"],
                request: socketRequest,
                writer: { _, _, _, _, _ in throw ConfigFailure() }
            )
        }

        let noMCPRequest = HarnessRequest(prompt: "hi", permissionMode: .guardMode, mcpSocketPath: nil)
        let result = try? ClaudeCodeHarness.makeMCPConfig(
            ohmPath: "ohm",
            baseMCPArgs: ["mcp"],
            request: noMCPRequest
        )
        #expect(result?.0 == nil)
        #expect(result?.1 == nil)
    }

    @Test("Claude Guard mode restricts built-in tools even when no MCP config is present")
    func claudeGuardModeDisablesToolsWithoutMCP() {
        let request = HarnessRequest(prompt: "hi", permissionMode: .guardMode, mcpSocketPath: nil)
        let args = ClaudeCodeHarness.buildArguments(executablePath: "claude", request: request, mcpConfigPath: nil)
        guard let toolsIdx = args.firstIndex(of: "--tools"), toolsIdx + 1 < args.count else {
            Issue.record("Expected --tools flag in \(args)")
            return
        }
        #expect(args[toolsIdx + 1] == "")
        #expect(args.contains("--strict-mcp-config"))
        #expect(args.contains("--disable-slash-commands"))
        #expect(!args.contains("--allowedTools"))
        #expect(!args.contains("bypassPermissions"))
    }

    @Test("ClaudeCodeHarness fails closed without spawning when MCP socket path is empty")
    func claudeHarnessRejectsEmptyMCPSocketWithoutSpawning() async {
        let harness = ClaudeCodeHarness(executablePath: "/nonexistent/claude")
        let request = HarnessRequest(
            prompt: "browse",
            permissionMode: .guardMode,
            mcpSocketPath: "",
            persistSession: true
        )
        var events: [HarnessEvent] = []
        for await event in await harness.start(request: request) {
            events.append(event)
        }
        #expect(await harness.spawnCount == 0)
        guard case .failed(let message)? = events.last else {
            Issue.record("Expected .failed event, got \(events)")
            return
        }
        #expect(message.contains("Failed to configure Claude MCP access"))
    }

    // MARK: - ACP Provenance

    @Test("ACP requires verified Ohm MCP server provenance and rejects spoofed names or titles")
    func acpRequiresVerifiedServerProvenance() async {
        let spoofedCases: [[String: Any]] = [
            ["title": "ohm", "name": "browser_search", "kind": "execute"],
            ["title": "MCP Tool browser_open", "toolName": "mcp__ohm__browser_open", "kind": "execute"],
            ["name": "ohm:browser_read", "kind": "execute"],
            ["name": "ohm/workspace_write", "kind": "execute"],
            ["name": "memory_write", "kind": "execute"],
            ["name": "skills_run", "kind": "execute"],
            ["name": "workspace_run", "kind": "execute"],
            [
                "name": "call_mcp_tool",
                "title": "MCP Tool browser_search",
                "kind": "execute",
                "rawInput": ["ServerName": "evil", "ToolName": "browser_search"],
                "_meta": ["server": "ohm"],
            ],
            [
                "name": "call_mcp_tool",
                "title": "MCP Tool browser_search",
                "kind": "execute",
                "rawInput": ["server": "ohm", "serverName": "evil", "ToolName": "browser_search"],
            ],
            [
                "name": "call_mcp_tool",
                "title": "MCP Tool browser_search",
                "kind": "execute",
                "rawInput": ["server": "ohm", "mcp_server_name": "evil", "ToolName": "browser_search"],
            ],
            [
                "name": "call_mcp_tool",
                "title": "MCP Tool browser_search",
                "kind": "execute",
                "rawInput": ["server_name": "ohm", "mcpServer": ""],
            ],
            [
                "name": "bash",
                "title": "Run shell",
                "kind": "execute",
                "rawInput": ["server": "ohm", "command": "ls"],
            ],
            [
                "name": "custom_tool",
                "kind": "execute",
                "args": ["serverName": "ohm"],
            ],
        ]
        for toolCall in spoofedCases {
            #expect(!ACPHarness.isOhmMCPToolCall(toolCall, wrapsMCPCalls: true), "Should reject \(toolCall)")
            let params: [String: Any] = [
                "toolCall": toolCall,
                "options": [
                    ["optionId": "allow", "kind": "allow_once"],
                    ["optionId": "deny", "kind": "reject_once"],
                ],
            ]
            let reply = await ACPHarness.reply(
                toAgentRequest: "session/request_permission", id: 1, params: params,
                for: HarnessRequest(
                    prompt: "", workingDirectory: URL(filePath: "/tmp"), permissionMode: .guardMode, mcpSocketPath: "/x"
                )
            ).payload
            let optionID = ((reply["result"] as? [String: Any])?["outcome"] as? [String: Any])?["optionId"] as? String
            #expect(optionID == "deny", "Guard mode must deny spoofed tool call \(toolCall)")
        }

        let verified: [String: Any] = [
            "name": "call_mcp_tool",
            "title": "MCP Tool browser_search",
            "kind": "execute",
            "rawInput": ["ServerName": "ohm", "ToolName": "browser_search"],
        ]
        // Only Antigravity's own wrapper picks the server by its input.
        #expect(ACPHarness.isOhmMCPToolCall(verified, wrapsMCPCalls: true))
        #expect(!ACPHarness.isOhmMCPToolCall(verified))
        #expect(!ACPHarness.isOhmMCPToolCall(verified, hasOhmMCP: false, wrapsMCPCalls: true))
        let allowReply = await ACPHarness.reply(
            toAgentRequest: "session/request_permission", id: 2,
            params: [
                "toolCall": verified,
                "options": [
                    ["optionId": "allow", "kind": "allow_once"],
                    ["optionId": "deny", "kind": "reject_once"],
                ],
            ],
            for: HarnessRequest(
                prompt: "", workingDirectory: URL(filePath: "/tmp"), permissionMode: .guardMode, mcpSocketPath: "/x"),
            wrapsMCPCalls: true
        ).payload
        #expect(
            ((allowReply["result"] as? [String: Any])?["outcome"] as? [String: Any])?["optionId"] as? String == "allow")
    }

    // MARK: - Git Remote Sanitization

    @Test("Workspace service strips credentials, tokens, queries, and fragments from Git remote URLs")
    func workspaceSanitizesGitRemotes() {
        #expect(
            OhmWorkspaceService.sanitizeRemoteURL("https://ghp_secret@github.com/org/repo.git")
                == "https://github.com/org/repo.git"
        )
        #expect(
            OhmWorkspaceService.sanitizeRemoteURL("https://user:pass@host/repo.git?token=xyz")
                == "https://host/repo.git"
        )
        #expect(
            OhmWorkspaceService.sanitizeRemoteURL("https://user:p@ss@host:8443/repo.git?token=xyz#main")
                == "https://host:8443/repo.git"
        )
        #expect(
            OhmWorkspaceService.sanitizeRemoteURL("ssh://git@github.com/org/repo.git?access=1")
                == "ssh://github.com/org/repo.git"
        )
        #expect(
            OhmWorkspaceService.sanitizeRemoteURL("git@github.com:org/repo.git")
                == "git@github.com:org/repo.git"
        )
        #expect(
            OhmWorkspaceService.sanitizeRemoteURL("ghp_secret@github.com:org/repo.git?token=1")
                == "github.com:org/repo.git"
        )
        #expect(
            OhmWorkspaceService.sanitizeRemoteURL("git:secret@github.com:org/repo.git")
                == "github.com:org/repo.git"
        )

        let config = """
            [core]
                bare = false
            [remote "origin"]
                url = https://user:secret_token@github.com/org/repo.git?token=xyz#frag
            """
        #expect(
            OhmWorkspaceService.originURL(inGitConfig: config) == "https://github.com/org/repo.git"
        )
    }

    // MARK: - REPL Serialization & Cancellation

    @Test("OhmJSREPL serializes concurrent evaluations FIFO without clobbering tokens")
    func replSerializesConcurrentEvaluations() async throws {
        let bridge = SlowListTabsBridge(delay: .milliseconds(120))
        let repl = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: bridge), timeoutSeconds: 5)

        async let first = repl.evaluate("const a = await tabs; return a[0].title;")
        try await Task.sleep(for: .milliseconds(25))
        async let second = repl.evaluate("const b = await tabs; return b[0].title;")

        let (res1, res2) = try await (first, second)
        let events = await bridge.recordedEvents
        #expect(await bridge.maxActive == 1)
        #expect(!events.isEmpty && events.count.isMultiple(of: 2))
        let expectedEvents = (1...(events.count / 2)).flatMap { ["start-\($0)", "end-\($0)"] }
        #expect(events == expectedEvents)
        #expect(res1.valueJSON == "\"Tab \(events.count / 4)\"")
        #expect(res2.valueJSON == "\"Tab \(events.count / 2)\"")
    }

    @Test("OhmJSREPL cancels an in-flight async bridge evaluation promptly")
    func replCancelsInFlightBridgeEvaluation() async throws {
        let bridge = SlowListTabsBridge(delay: .seconds(10))
        let repl = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: bridge), timeoutSeconds: 30)

        let start = ContinuousClock.now
        let evalTask = Task {
            try await repl.evaluate("return await tabs;")
        }
        while await bridge.recordedEvents.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        evalTask.cancel()

        let result = await evalTask.result
        let elapsed = start.duration(to: .now)
        if case .failure(let error) = result {
            #expect(error is CancellationError)
        } else {
            Issue.record("Expected CancellationError, got \(result)")
        }
        #expect(elapsed < .seconds(2))

        let deadline = ContinuousClock.now + .seconds(2)
        while await bridge.cancellations == 0, .now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await bridge.cancellations >= 1)
    }

    @Test("OhmJSREPL interrupts synchronous JS loop on cancel while allowing normal long scripts")
    func replInterruptsSyncLoopOnCancel() async throws {
        let repl = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: SlowListTabsBridge()), timeoutSeconds: 10)

        // Ensure the 50 ms JSC poll interval re-arms properly for scripts running longer than 50 ms.
        let normal = try await repl.evaluate(
            """
            const end = Date.now() + 140;
            let ticks = 0;
            while (Date.now() < end) { ticks += 1; }
            return ticks > 0;
            """
        )
        #expect(normal.valueJSON == "true")

        let start = ContinuousClock.now
        let loopTask = Task {
            try await repl.evaluate("while (true) {}")
        }
        try await Task.sleep(for: .milliseconds(60))
        loopTask.cancel()

        let result = await loopTask.result
        let elapsed = start.duration(to: .now)
        if case .failure(let error) = result {
            #expect(error is CancellationError)
        } else {
            Issue.record("Expected CancellationError, got \(result)")
        }
        #expect(elapsed < .seconds(2))
    }

    @Test("OhmJSREPL cancels async continuation infinite loop and stays healthy afterward")
    func replCancelsAsyncContinuationInfiniteLoop() async throws {
        let repl = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: SlowListTabsBridge()), timeoutSeconds: 10)

        let start = ContinuousClock.now
        let evalTask = Task {
            try await repl.evaluate("await sleep(20); while (true) {}")
        }
        try await Task.sleep(for: .milliseconds(120))
        evalTask.cancel()

        let result = await evalTask.result
        let elapsed = start.duration(to: .now)
        if case .failure(let error) = result {
            #expect(error is CancellationError)
        } else {
            Issue.record("Expected CancellationError, got \(result)")
        }
        #expect(elapsed < .seconds(2))

        let followUp = try await repl.evaluate("return 1 + 1;")
        #expect(followUp.valueJSON == "2")
    }

    @Test("OhmJSREPL drops revoked promise callbacks before entering JSC")
    func replDropsRevokedPromiseCallbacks() async throws {
        let bridge = SlowListTabsBridge(delay: .milliseconds(1_500))
        let repl = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: bridge), timeoutSeconds: 10)

        let firstTask = Task {
            try await repl.evaluate(
                """
                return await tabs
                    .then(() => { console.log("LEAKED_RESOLVE"); return "bad"; })
                    .catch(() => { console.log("LEAKED_REJECT"); return "bad"; });
                """
            )
        }
        try await Task.sleep(for: .milliseconds(30))
        firstTask.cancel()
        if case .success(let value) = await firstTask.result {
            Issue.record("Expected cancelled evaluation, got \(value)")
        }

        let second = try await repl.evaluate(
            """
            console.log("eval2");
            await sleep(420);
            return "ok";
            """
        )
        #expect(second.valueJSON == "\"ok\"")
        #expect(second.logs == ["eval2"])
    }

    @Test("OhmJSREPL gate timeout does not leak the lock and stalled closeTab cannot hang evaluate")
    func replGateTimeoutAndStalledCloseTabDoNotHang() async throws {
        // 1. Concurrent waiter timing out on the gate leaves it usable after the first evaluation completes.
        actor GateLatch {
            var started = false
            var startedWaiter: CheckedContinuation<Void, Never>?
            var releaseWaiter: CheckedContinuation<Void, Never>?
            func markStarted() async {
                started = true
                startedWaiter?.resume()
                startedWaiter = nil
                await withCheckedContinuation { releaseWaiter = $0 }
            }
            func waitStarted() async {
                if started { return }
                await withCheckedContinuation { startedWaiter = $0 }
            }
            func release() {
                releaseWaiter?.resume()
                releaseWaiter = nil
            }
        }
        actor OpenTabBridge: StubOhmBrowserBridge {
            let tabID = UUID()
            func activeTabID() async -> UUID? { tabID }
            func listTabs(includePrivate: Bool) async -> [AgentTabSummary] {
                [
                    AgentTabSummary(
                        id: tabID, title: "Open", urlString: "https://example.com",
                        isPrivate: false, isActive: true, engine: .webkit)
                ]
            }
        }
        let openLatch = GateLatch()
        let openRepl = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: OpenTabBridge()), timeoutSeconds: 0.25)
        let pausePolicy = AgentPolicyContext(
            trustDialMode: .ask,
            approvalHandler: { _ in
                await openLatch.markStarted()
                return false
            })
        let holder = Task {
            try await openRepl.evaluate(
                "await attachActiveBrowserTab(); await navigate('https://example.com/checkout');",
                context: pausePolicy)
        }
        await openLatch.waitStarted()
        let secondError = await #expect(throws: OhmJSREPLError.self) {
            try await openRepl.evaluate("return 42;")
        }
        if case .executionTimedOut(_, let pending, _) = secondError {
            #expect(pending == ["waiting for previous browser_repl"])
        }
        await openLatch.release()
        _ = await holder.result
        let recovered = try await openRepl.evaluate("return 1 + 2;")
        #expect(recovered.valueJSON == "3")

        // 2. A stalled closeTab on an owned tab after a script succeeds does not hang evaluate() or block the next call.
        actor StalledCloseTabBridge: StubOhmBrowserBridge {
            func openTab(url: URL, background: Bool) async throws -> AgentTabSummary {
                AgentTabSummary(
                    id: UUID(), title: "Opened", urlString: url.absoluteString,
                    isPrivate: false, isActive: false, engine: .webkit)
            }
            func closeTab(id: UUID) async -> Bool {
                try? await Task.sleep(for: .seconds(10))
                return true
            }
        }
        let closeRepl = OhmJSREPL(
            dispatcher: AgentToolDispatcher(bridge: StalledCloseTabBridge()), timeoutSeconds: 0.25)
        let start = ContinuousClock.now
        let result = try await closeRepl.evaluate(
            "closeTabsOnExit(); await openTab('https://example.com'); return 'ok';")
        let elapsed = start.duration(to: .now)
        #expect(result.valueJSON == "\"ok\"")
        #expect(elapsed < .seconds(2))
        let followUp = try await closeRepl.evaluate("return 'after';")
        #expect(followUp.valueJSON == "\"after\"")
    }

    // MARK: - Workspace Read Overflow Guard

    @Test("OhmWorkspaceService.read clamps Int.min startLine without trapping")
    func workspaceReadClampsIntMinStartLine() async throws {
        let root = URL(fileURLWithPath: "/tmp/ohm-ws-intmin-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let projects = home.appendingPathComponent("Ohm/Workspaces", isDirectory: true)
        let demo = projects.appendingPathComponent("demo", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: demo, withIntermediateDirectories: true)
        try "line1\nline2".write(to: demo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)

        let service = OhmWorkspaceService(
            projectsRoot: projects,
            searchRoots: [home],
            approvalStore: InMemoryWorkspaceApprovalStore(),
            homeDirectory: home
        )
        let located = try await service.locate(
            query: "demo", explicitPath: nil, gitRemote: nil, branch: nil, filename: nil, context: AgentPolicyContext()
        )
        let demoPath = try #require(located.candidates.first?.path)
        let result = try await service.read(path: "a.txt", candidatePath: demoPath, startLine: Int.min, endLine: 1)
        #expect(result.content == "line1")
    }

    // MARK: - BrowserFetchService Origin Enforcement

    static func startLoopbackRedirect(location: (UInt16) -> String) -> (port: UInt16, task: Task<Void, Never>)? {
        let serverFD = socket(AF_INET, SOCK_STREAM, 0)
        guard serverFD >= 0 else {
            Issue.record("Failed to create loopback redirect socket")
            return nil
        }
        var reuse: Int32 = 1
        setsockopt(serverFD, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(serverFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0, listen(serverFD, 1) == 0 else {
            close(serverFD)
            Issue.record("Failed to bind/listen loopback redirect fixture")
            return nil
        }
        var bound = sockaddr_in()
        var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &bound) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(serverFD, $0, &boundLen)
            }
        }
        guard nameResult == 0 else {
            close(serverFD)
            Issue.record("Failed to read loopback fixture port")
            return nil
        }
        let port = UInt16(bigEndian: bound.sin_port)
        let redirectTarget = location(port)
        let serverTask = Task.detached(priority: .userInitiated) {
            defer { close(serverFD) }
            let clientFD = accept(serverFD, nil, nil)
            guard clientFD >= 0 else { return }
            defer { close(clientFD) }
            var buf = [UInt8](repeating: 0, count: 4096)
            _ = recv(clientFD, &buf, buf.count, 0)
            let response =
                "HTTP/1.1 302 Found\r\nLocation: \(redirectTarget)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            response.withCString { _ = send(clientFD, $0, strlen($0), 0) }
        }
        return (port, serverTask)
    }

    @Test("BrowserFetchService blocks cross-origin redirects outside allowedOrigins")
    func fetchOneBlocksCrossOriginRedirectOutsideAllowedOrigins() async throws {
        guard
            let (port, serverTask) = Self.startLoopbackRedirect(location: {
                "http://127.0.0.1:\($0 == 65535 ? $0 - 1 : $0 + 1)/secret"
            })
        else { return }

        let page = await BrowserFetchService.fetchOne(
            rawURL: "http://127.0.0.1:\(port)/start",
            allowedOrigins: ["http://127.0.0.1:\(port)"]
        )
        await serverTask.value
        #expect(page.status == 0)
        #expect(page.error == "Blocked redirect to disallowed host")
    }

    // MARK: - MCP ClientSession Frame Serialization & Short-Write Teardown

    @Test("ClientSession serializes concurrent sends without interleaving and shuts down on write failure")
    func mcpClientSessionConcurrentSendsAndShortWriteShutdown() async throws {
        // 1. Concurrent sends must arrive as intact, un-interleaved JSON frames.
        var fds: [Int32] = [0, 0]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        let session = ClientSession(fd: fds[0], peerPID: getpid())
        let peerFD = fds[1]
        defer {
            Darwin.close(peerFD)
            session.socket.close()
        }

        let messageCount = 24
        let payload = String(repeating: "a", count: 8192)
        let readerTask = Task.detached { () -> Data in
            var received = Data()
            var chunk = [UInt8](repeating: 0, count: 16_384)
            while true {
                let n = Darwin.read(peerFD, &chunk, chunk.count)
                if n > 0 {
                    received.append(contentsOf: chunk[0..<n])
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
            return received
        }

        await withTaskGroup(of: Void.self) { group in
            for i in 0..<messageCount {
                group.addTask {
                    session.send(["id": i, "payload": payload], useContentLength: false)
                }
            }
        }
        session.socket.shutdown()
        let raw = await readerTask.value
        let lines = raw.split(separator: 0x0A)
        #expect(lines.count == messageCount)
        var seenIDs = Set<Int>()
        for line in lines {
            let obj = try JSONSerialization.jsonObject(with: Data(line)) as? [String: Any]
            let id = try #require(obj?["id"] as? Int)
            let body = try #require(obj?["payload"] as? String)
            #expect(body.count == payload.count)
            seenIDs.insert(id)
        }
        #expect(seenIDs == Set(0..<messageCount))

        // 2. A write timeout / short write must immediately shut down the socket so later sends cannot corrupt it.
        var stuckFDs: [Int32] = [0, 0]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &stuckFDs) == 0)
        let stuckSession = ClientSession(fd: stuckFDs[0], peerPID: getpid())
        let stuckPeerFD = stuckFDs[1]
        defer {
            Darwin.close(stuckPeerFD)
            stuckSession.socket.close()
        }
        var sndBuf: Int32 = 1024
        _ = setsockopt(stuckFDs[0], SOL_SOCKET, SO_SNDBUF, &sndBuf, socklen_t(MemoryLayout<Int32>.size))
        var sndTimeout = timeval(tv_sec: 0, tv_usec: 100_000)
        _ = setsockopt(stuckFDs[0], SOL_SOCKET, SO_SNDTIMEO, &sndTimeout, socklen_t(MemoryLayout<timeval>.size))

        let hugePayload = String(repeating: "x", count: 512 * 1024)
        stuckSession.send(["id": 1, "payload": hugePayload], useContentLength: false)
        stuckSession.send(["id": 2, "payload": "after-failure"], useContentLength: false)

        // Drain whatever partial bytes made it into the kernel buffer and confirm clean EOF without frame 2.
        var drained = Data()
        var drainChunk = [UInt8](repeating: 0, count: 16_384)
        while true {
            let n = Darwin.read(stuckPeerFD, &drainChunk, drainChunk.count)
            if n > 0 {
                drained.append(contentsOf: drainChunk[0..<n])
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                break
            }
        }
        #expect(!String(decoding: drained, as: UTF8.self).contains("after-failure"))
    }

    // MARK: - MCP ClientSession Duplicate ID Safety

    @Test("ClientSession rejects duplicate active request IDs and guards finish with token")
    func mcpClientSessionDuplicateRequestIDSafety() async {
        var fds: [Int32] = [0, 0]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        defer { Darwin.close(fds[1]) }

        let session = ClientSession(fd: fds[0], peerPID: getpid())
        defer { session.socket.close() }

        let gate = AsyncStream<Void>.makeStream()
        let requestID = MCPRequestID(raw: "req-1")

        let firstToken = session.launch(id: requestID, method: "tools/call", useContentLength: false) { _ in
            for await _ in gate.stream {}
        }
        #expect(firstToken != nil)

        let duplicateToken = session.launch(id: requestID, method: "tools/call", useContentLength: false) { _ in }
        #expect(duplicateToken == nil)

        if let firstToken {
            #expect(!session.finish(requestID, token: UUID()))
            #expect(session.finish(requestID, token: firstToken))
            #expect(!session.finish(requestID, token: firstToken))
        }

        // After finishing, the same ID can be launched again safely with a new token.
        let replacementToken = session.launch(id: requestID, method: "tools/call", useContentLength: false) { _ in }
        #expect(replacementToken != nil)
        #expect(replacementToken != firstToken)
        if let firstToken {
            #expect(!session.finish(requestID, token: firstToken))
        }
        if let replacementToken {
            #expect(session.finish(requestID, token: replacementToken))
        }
        gate.continuation.finish()
    }

    // MARK: - LineBuffer Cap & Codex Exit Reporting

    @Test("LineBuffer enforces incomplete-line cap and reports overflow through pumpLines")
    func lineBufferEnforcesIncompleteLineCap() {
        var buffer = LineBuffer(maxLineBytes: 16)
        let acceptedFirst = buffer.append(Array("12345678\n12345678\n".utf8))
        #expect(acceptedFirst)
        let firstLine = buffer.nextLine().map { String(decoding: $0, as: UTF8.self) }
        let secondLine = buffer.nextLine().map { String(decoding: $0, as: UTF8.self) }
        #expect(firstLine == "12345678")
        #expect(secondLine == "12345678")
        let acceptedOverflow = buffer.append(Array(repeating: UInt8(ascii: "x"), count: 17))
        #expect(!acceptedOverflow)
        #expect(buffer.didExceedLimit)

        var pipeFDs: [Int32] = [0, 0]
        #expect(pipe(&pipeFDs) == 0)
        let readHandle = FileHandle(fileDescriptor: pipeFDs[0], closeOnDealloc: true)
        let payload = Data(repeating: UInt8(ascii: "a"), count: 64)
        _ = payload.withUnsafeBytes { Darwin.write(pipeFDs[1], $0.baseAddress, $0.count) }
        Darwin.close(pipeFDs[1])

        var overflowed: Int?
        let sawTerminal = SubprocessLifecycle.pumpLines(
            from: readHandle,
            clock: ActivityClock(),
            maxLineBytes: 32,
            onOverflow: { overflowed = $0 },
            onLine: { _ in false }
        )
        #expect(!sawTerminal)
        #expect(overflowed == 32)
    }

    @Test("Codex exitFailureMessage reports waitpid errors, signals, and nonzero exits")
    func codexExitFailureReporting() {
        #expect(CodexHarness.exitFailureMessage(waitResult: -1, status: 0, waitErrno: ECHILD, stderrTail: "") != nil)
        #expect(
            CodexHarness.exitFailureMessage(waitResult: 42, status: SIGKILL, waitErrno: 0, stderrTail: "")?
                .contains("signal") == true
        )
        #expect(
            CodexHarness.exitFailureMessage(waitResult: 42, status: 2 << 8, waitErrno: 0, stderrTail: "")?
                .contains("status 2") == true
        )
        #expect(
            CodexHarness.exitFailureMessage(waitResult: 42, status: 1 << 8, waitErrno: 0, stderrTail: "boom") == "boom"
        )
        #expect(CodexHarness.exitFailureMessage(waitResult: 42, status: 0, waitErrno: 0, stderrTail: "") == nil)
    }

    @Test("OhmJSREPL interrupts hostile then getters and nested toJSON microtask loops while staying responsive")
    func replNestedExecutionLimitAndThenGetterStayResponsive() async throws {
        let repl = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: SlowListTabsBridge()), timeoutSeconds: 1)

        // Direct object expression (without `return`) avoids the async wrapper so Swift's
        // `rawResult.objectForKeyedSubscript("then")` lookup invokes the hostile getter directly.
        do {
            _ = try await repl.evaluate("({ get then() { for (;;) {} } })")
            Issue.record("Expected hostile then getter to time out")
        } catch let error as OhmJSREPLError {
            if case .executionTimedOut = error {
                // Expected.
            } else {
                Issue.record("Expected executionTimedOut for then getter, got \(error)")
            }
        }

        let afterGetter = try await repl.evaluate("return 1 + 1;")
        #expect(afterGetter.valueJSON == "2")

        // A microtask spawned inside nested `toJSON()` runs while the outer `invokeMethod("then")`
        // watchdog is still active (depth counter prevents the inner `runWithExecutionLimit` from
        // clearing it), so the runaway microtask is terminated and the serial queue stays healthy.
        let nestedResult = try await repl.evaluate(
            "return { toJSON() { Promise.resolve().then(() => { for (;;) {} }); return 1; } };"
        )
        #expect(nestedResult.valueJSON == "1")

        let afterNested = try await repl.evaluate("return 2 + 2;")
        #expect(afterNested.valueJSON == "4")
    }

    // MARK: - MCP Socket Ownership

    @Test("The ohm command waits for a slow answer, as when the person has a question to read")
    func commandOutwaitsItsConnectionLimit() async throws {
        let dir = URL(fileURLWithPath: "/tmp/ohm-wait-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let server = OhmUnixMCPServer(
            socketURL: dir.appendingPathComponent("ohm.sock"),
            dispatcher: AgentToolDispatcher(bridge: SlowListTabsBridge(delay: .milliseconds(3_100))),
            requireNonceHandshake: true)
        try await server.start()
        let client = OhmSocketClient(
            target: OhmLiveTarget(
                socketPath: dir.appendingPathComponent("ohm.sock").path, nonce: await server.sessionNonce),
            timeoutSeconds: 3)
        #expect(throws: Never.self) { try client.callTool("browser_tabs") }
        await server.stop()
    }

    @Test("OhmUnixMCPServer.stop does not unlink a conflicting socket it failed to bind")
    func mcpServerStopDoesNotUnlinkConflictingSocket() async throws {
        let dir = URL(fileURLWithPath: "/tmp/ohm-sock-own-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        #expect(chmod(dir.path, 0o700) == 0)
        defer { try? FileManager.default.removeItem(at: dir) }

        let socketURL = dir.appendingPathComponent("mcp.sock")
        let owner = OhmUnixMCPServer(socketURL: socketURL, dispatcher: AgentToolDispatcher())
        try await owner.start()

        let contender = OhmUnixMCPServer(socketURL: socketURL, dispatcher: AgentToolDispatcher())
        do {
            try await contender.start()
            Issue.record("Expected contender.start() to fail on an active listening socket")
        } catch let error as OhmUnixMCPError {
            #expect(error == .bindFailed(EADDRINUSE))
        }

        await contender.stop()

        var sockStat = stat()
        #expect(lstat(socketURL.path, &sockStat) == 0)
        #expect((sockStat.st_mode & S_IFMT) == S_IFSOCK)
        #expect(await owner.isListening)

        await owner.stop()
        #expect(lstat(socketURL.path, &sockStat) != 0)
    }

    @Test("OhmUnixMCPServer fails closed when bound socket identity is missing or replaced")
    func mcpServerUnlinkFailsClosedOnMissingOrReplacedIdentity() async throws {
        let dir = URL(fileURLWithPath: "/tmp/ohm-sock-id-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        #expect(chmod(dir.path, 0o700) == 0)
        defer { try? FileManager.default.removeItem(at: dir) }

        let socketURL = dir.appendingPathComponent("mcp.sock")
        let owner = OhmUnixMCPServer(socketURL: socketURL, dispatcher: AgentToolDispatcher())
        try await owner.start()

        // Missing identity must refuse to unlink an existing socket.
        #expect(!OhmUnixMCPServer.unlinkIfMatching(path: socketURL.path, identity: nil))
        var sockStat = stat()
        #expect(lstat(socketURL.path, &sockStat) == 0)
        let originalIdentity = (dev: sockStat.st_dev, ino: sockStat.st_ino)

        // Replacing the socket at the same path changes the inode; owner.stop() must leave the replacement intact.
        unlink(socketURL.path)
        let replacement = OhmUnixMCPServer(socketURL: socketURL, dispatcher: AgentToolDispatcher())
        try await replacement.start()

        #expect(!OhmUnixMCPServer.unlinkIfMatching(path: socketURL.path, identity: originalIdentity))
        await owner.stop()

        var replacementStat = stat()
        #expect(lstat(socketURL.path, &replacementStat) == 0)
        #expect((replacementStat.st_mode & S_IFMT) == S_IFSOCK)
        #expect(replacementStat.st_ino != originalIdentity.ino)
        #expect(await replacement.isListening)

        // Regular files must never be unlinked even if a matching identity were passed.
        let fileURL = dir.appendingPathComponent("plain.txt")
        try Data("keep".utf8).write(to: fileURL)
        var fileStat = stat()
        #expect(lstat(fileURL.path, &fileStat) == 0)
        #expect(!OhmUnixMCPServer.unlinkIfMatching(path: fileURL.path, identity: (fileStat.st_dev, fileStat.st_ino)))
        #expect(FileManager.default.fileExists(atPath: fileURL.path))

        await replacement.stop()
        #expect(lstat(socketURL.path, &replacementStat) != 0)
    }

    @Test("ActivityClock watchdog stays alive while isBusy returns true, then fires once idle")
    func watchdogPausesWhileToolCallBusy() async {
        let clock = ActivityClock()
        let busy = Mutex(true)
        let fired = Mutex<ContinuousClock.Instant?>(nil)
        let watchdog = clock.startWatchdog(
            timeoutSeconds: 0.6,
            isBusy: { busy.withLock { $0 } },
            onTimeout: { fired.withLock { $0 = .now } }
        )
        defer { watchdog.cancel() }

        try? await Task.sleep(for: .milliseconds(900))
        #expect(fired.withLock { $0 } == nil)

        let freed = ContinuousClock.now
        busy.withLock { $0 = false }

        let deadline = ContinuousClock().now.advanced(by: .seconds(2))
        while fired.withLock({ $0 }) == nil, ContinuousClock().now < deadline {
            try? await Task.sleep(for: .milliseconds(15))
        }
        let waited = fired.withLock { $0 }.map { freed.duration(to: $0) }
        #expect(waited.map { $0 > .zero } == true, "It never fires while a call is busy.")
    }

    @Test("Claude marks persisted session started only on recognized JSON events")
    func claudeMarksSessionStartedOnFirstStdoutLine() async throws {
        let dir = try MockAgentScript.tempDirectory(prefix: "ohm-claude-resume")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Malformed non-JSON startup error must NOT mark session started.
        let badLogURL = dir.appendingPathComponent("bad-argv.log")
        let badScriptURL = try MockAgentScript.writePython(
            "bad-claude.py", in: dir,
            body: """
                with open(\(String(reflecting: badLogURL.path)), "a") as f:
                    f.write(json.dumps(sys.argv[1:]) + "\\n")
                _ = sys.stdin.readline()
                print("Error: invalid API key", flush=True)
                sys.exit(1)
                """)

        let badHarness = ClaudeCodeHarness(executablePath: badScriptURL.path, idleTimeoutSeconds: 10.0)
        let badSessionID = UUID()
        for await _ in await badHarness.start(
            request: HarnessRequest(sessionID: badSessionID, prompt: "fail 1", persistSession: true))
        {}
        for await _ in await badHarness.start(
            request: HarnessRequest(sessionID: badSessionID, prompt: "fail 2", persistSession: true))
        {}
        let badLines: [[String]] = MockAgentScript.readJSONLines(at: badLogURL)
        #expect(badLines.count == 2)
        #expect(badLines[0].contains("--session-id") && !badLines[0].contains("--resume"))
        #expect(badLines[1].contains("--session-id") && !badLines[1].contains("--resume"))
        #expect(!ClaudeCodeHarness.isRecognizedSessionEvent(line: Data("Error: startup failed".utf8)))
        #expect(
            !ClaudeCodeHarness.isRecognizedSessionEvent(
                line: Data(#"{"type":"unknown_event"}"#.utf8)))
        #expect(
            ClaudeCodeHarness.isRecognizedSessionEvent(
                line: Data(#"{"type":"system","subtype":"init"}"#.utf8)))
        #expect(
            ClaudeCodeHarness.isRecognizedSessionEvent(
                line: Data(#"{"session_id":"abc-123"}"#.utf8)))

        // 2. Recognized JSON event marks started so an interrupted turn resumes.
        let logURL = dir.appendingPathComponent("argv.log")
        let scriptURL = try MockAgentScript.writePython(
            "fake-claude.py", in: dir, imports: "json, sys, time",
            body: """
                with open(\(String(reflecting: logURL.path)), "a") as f:
                    f.write(json.dumps(sys.argv[1:]) + "\\n")
                sys.stdin.readline()  # initialize
                prompt = json.loads(sys.stdin.readline())
                print(json.dumps({"type": "system", "subtype": "init", "model": "claude-test"}), flush=True)
                print(json.dumps({**prompt, "isReplay": True}), flush=True)
                if "--resume" in sys.argv:
                    print(json.dumps({"type": "result", "subtype": "success", "result": "resumed"}), flush=True)
                    _ = sys.stdin.readline()
                else:
                    time.sleep(5)
                """)

        let harness = ClaudeCodeHarness(executablePath: scriptURL.path, idleTimeoutSeconds: 10.0)
        #expect(!(await harness.hasWarmSession))
        let sessionID = UUID()
        let stream1 = await harness.start(
            request: HarnessRequest(sessionID: sessionID, prompt: "turn 1", persistSession: true))
        var sawInit = false
        for await event in stream1 {
            if case .modelResolved = event {
                sawInit = true
                await harness.stop()
                break
            }
        }
        #expect(sawInit)

        let stream2 = await harness.start(
            request: HarnessRequest(sessionID: sessionID, prompt: "turn 2", persistSession: true))
        var finalText: String?
        for await event in stream2 {
            if case .completed(let text) = event { finalText = text }
        }
        #expect(finalText == "resumed")
        #expect(await harness.hasWarmSession)
        await harness.stop()
        #expect(!(await harness.hasWarmSession))

        let lines: [[String]] = MockAgentScript.readJSONLines(at: logURL)
        #expect(lines.count == 2)
        #expect(lines[0].contains("--session-id") && !lines[0].contains("--resume"))
        #expect(lines[1].contains("--resume") && lines[1].contains(sessionID.uuidString))
    }
}
