import Darwin
import Foundation
import ImageIO
import OhmCore
import Synchronization
import Testing

@testable import OhmAgentRuntime

// MARK: - Test Doubles

/// A bridge with a localhost dev tab, a remote tab, and a Private Space tab, recording every new-tool call.
private actor DevToolsBridge: StubOhmBrowserBridge {
    nonisolated let workSpace = AgentSpaceSummary(id: UUID(), name: "Work", isActive: true, tabCount: 2)
    nonisolated let localTab: AgentTabSummary
    nonisolated let remoteTab = AgentTabSummary(id: UUID(), title: "Shop", urlString: "https://shop.example.com/")
    nonisolated let privateTab = AgentTabSummary(
        id: UUID(), title: "Bank", urlString: "https://bank.example.com/", isPrivate: true)

    var evaluatedScripts: [String] = []
    var consoleClears = 0
    var consoleOverride: [AgentConsoleEntry]?
    var networkOverride: [AgentNetworkEntry]?
    var screenshotPNG = Data()
    var slowScreenshots = false
    var screenshotStarted = false
    var screenshotCancelled = false

    init() {
        localTab = AgentTabSummary(
            id: UUID(), title: "Dev", urlString: "http://localhost:3000/", isActive: true,
            spaceID: workSpace.id, spaceName: "Work", splitSide: "leading", isPinned: true)
    }

    func setTelemetry(console: [AgentConsoleEntry], network: [AgentNetworkEntry]) {
        consoleOverride = console
        networkOverride = network
    }
    func setScreenshot(_ data: Data, slow: Bool = false) {
        screenshotPNG = data
        slowScreenshots = slow
    }
    func forgetScreenshots() { (screenshotStarted, screenshotCancelled) = (false, false) }
    func listTabs(includePrivate: Bool) async -> [AgentTabSummary] {
        [localTab, remoteTab] + (includePrivate ? [privateTab] : [])
    }
    func activeTabID() async -> UUID? { localTab.id }
    func openTab(url: URL, background: Bool) async throws -> AgentTabSummary {
        AgentTabSummary(id: UUID(), title: "New", urlString: url.absoluteString)
    }
    func closeTab(id: UUID) async -> Bool { true }
    func focusTab(id: UUID) async -> Bool { true }
    func switchEngine(tabID: UUID, compatibility: Bool) async -> Bool { true }
    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?, rootRef: String?)
        async throws -> AgentSnapshotResult
    {
        AgentSnapshotResult(
            tree: "[e1] button \"Save\"", diff: "", generation: 1, url: localTab.urlString, title: "Dev", refsCount: 1)
    }
    func readPage(tabID: UUID, options: AgentPageReadOptions) async throws -> AgentPageReadResult {
        let tab = await listTabs(includePrivate: true).first { $0.id == tabID }
        return AgentPageReadResult(
            title: tab?.title ?? "", url: tab?.urlString ?? "",
            paragraphs: ["Hello from \(tab?.title ?? "?")."], links: [])
    }
    func act(
        tabID: UUID, ref: String, action: String, text: String?, clearFirst: Bool, expectedGeneration: Int?,
        place: AgentActPlace
    ) async throws -> AgentActResult {
        AgentActResult(ok: true, ref: ref, action: action)
    }
    func screenshot(tabID: UUID, annotated: Bool, fullPage: Bool) async throws -> Data {
        if slowScreenshots {
            screenshotStarted = true
            do { try await Task.sleep(for: .seconds(30)) } catch {
                screenshotCancelled = true
                throw error
            }
        }
        return screenshotPNG
    }
    func evaluateReadOnly(tabID: UUID, expression: String) async throws -> String { "preset:\(expression.prefix(14))" }
    func evaluateScript(tabID: UUID, expression: String, inPageWorld: Bool, expectedOrigin: String?) async throws
        -> String
    {
        evaluatedScripts.append(expression)
        return "42"
    }
    func consoleEntries(tabID: UUID, level: AgentConsoleLevel?, limit: Int, clear: Bool) async throws
        -> [AgentConsoleEntry]
    {
        if clear { consoleClears += 1 }
        // Deliberately unfiltered: the dispatcher must enforce `level` and `limit` itself.
        return consoleOverride ?? [
            AgentConsoleEntry(level: .log, message: "booted", timestampMs: 1),
            AgentConsoleEntry(
                level: .error, message: "TypeError: x is undefined", source: "http://localhost:3000/app.js:4:2",
                timestampMs: 2),
            AgentConsoleEntry(level: .warn, message: "slow render", timestampMs: 3),
            AgentConsoleEntry(level: .error, message: "Failed to load /api/user", timestampMs: 4),
        ]
    }
    func networkEntries(tabID: UUID, statusMin: Int?, urlContains: String?, limit: Int, clear: Bool) async throws
        -> [AgentNetworkEntry]
    {
        networkOverride ?? [
            AgentNetworkEntry(
                method: "GET", url: "http://localhost:3000/", status: 200, resourceType: "document", timestampMs: 1),
            AgentNetworkEntry(
                method: "GET", url: "http://localhost:3000/api/user", status: 500, resourceType: "fetch",
                timestampMs: 2),
            AgentNetworkEntry(
                method: "POST", url: "http://localhost:3000/api/log", errorText: "net::ERR_CONNECTION_REFUSED",
                timestampMs: 3),
            AgentNetworkEntry(
                method: "GET", url: "http://localhost:3000/logo.png", status: 404, resourceType: "image",
                timestampMs: 4),
        ]
    }
    func listSpaces() async -> [AgentSpaceSummary] { [workSpace] }
}

/// A blocking read on its own thread, so parallel tests never starve Swift's cooperative pool.
func readLineOffPool(_ fd: Int32) async -> String? {
    await withCheckedContinuation { continuation in
        Thread.detachNewThread { continuation.resume(returning: OhmMCPStdioBridge.readLineFromFD(fd)) }
    }
}

/// Runs `OhmMCPStdioBridge` on pipes (on a dedicated thread) like an MCP client app would.
final class StdioHarness: Sendable {
    let toBridge: Int32
    let fromBridge: Int32
    private final class ExitBox: Sendable { let code = Mutex<Int32?>(nil) }
    private let exitBox = ExitBox()
    private let done = DispatchGroup()

    init(options: OhmMCPStdioBridge.Options) {
        var input: [Int32] = [-1, -1]
        var output: [Int32] = [-1, -1]
        _ = pipe(&input)
        _ = pipe(&output)
        let (inRead, outWrite) = (input[0], output[1])
        toBridge = input[1]
        fromBridge = output[0]
        done.enter()
        Thread.detachNewThread { [exitBox, done] in
            let code = OhmMCPStdioBridge.run(options: options, inputFD: inRead, outputFD: outWrite)
            close(inRead)
            close(outWrite)
            exitBox.code.withLock { $0 = code }
            done.leave()
        }
    }

    func send(_ object: [String: Any]) {
        var data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        data.append(0x0A)
        _ = OhmMCPStdioBridge.writeAll(fd: toBridge, data: data)
    }

    func request(_ id: Int, _ method: String, _ params: [String: Any] = [:]) async throws -> [String: Any] {
        send(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        return try await readReply()
    }

    func readReply() async throws -> [String: Any] {
        try #require(await readLineOffPool(fromBridge).flatMap(OhmJSON.parseObject))
    }

    /// Closes stdin and returns the bridge's exit code.
    func finish() async -> Int32 {
        close(toBridge)
        await withCheckedContinuation { continuation in done.notify(queue: .global()) { continuation.resume() } }
        close(fromBridge)
        return exitBox.code.withLock { $0 } ?? -1
    }
}

private final class Counter: Sendable {
    private let value = Mutex(0)
    func increment() { value.withLock { $0 += 1 } }
    var count: Int { value.withLock { $0 } }
}

private func withTempDir(_ tag: String, _ body: (URL) async throws -> Void) async throws {
    let dir = URL(fileURLWithPath: "/tmp/ohm-\(tag)-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    chmod(dir.path, 0o700)
    defer { try? FileManager.default.removeItem(at: dir) }
    try await body(dir)
}

private func withTempDirSync(_ tag: String, _ body: (URL) throws -> Void) throws {
    let dir = URL(fileURLWithPath: "/tmp/ohm-\(tag)-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    chmod(dir.path, 0o700)
    defer { try? FileManager.default.removeItem(at: dir) }
    try body(dir)
}

private func connectRaw(_ path: String) throws -> Int32 {
    try #require(OhmMCPStdioBridge.connectUnixSocket(path: path))
}

private func rawRPC(_ fd: Int32, _ object: [String: Any]) async throws -> [String: Any] {
    var data = try JSONSerialization.data(withJSONObject: object)
    data.append(0x0A)
    _ = OhmMCPStdioBridge.writeAll(fd: fd, data: data)
    return try #require(await readLineOffPool(fd).flatMap(OhmJSON.parseObject))
}

private func toolText(_ reply: [String: Any]) -> String {
    let content = ((reply["result"] as? [String: Any])?["content"] as? [[String: Any]]) ?? []
    return (content.first { $0["type"] as? String == "text" }?["text"] as? String) ?? ""
}

private func isToolError(_ reply: [String: Any]) -> Bool {
    (reply["result"] as? [String: Any])?["isError"] as? Bool == true
}

private func waitUntil(_ condition: @Sendable () async -> Bool) async {
    let deadline = ContinuousClock.now + .seconds(5)
    while !(await condition()), ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(10))
    }
}

private func makePNG(width: Int, height: Int) -> Data {
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let output = NSMutableData()
    let destination = CGImageDestinationCreateWithData(output as CFMutableData, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    CGImageDestinationFinalize(destination)
    return output as Data
}

private func authenticate(_ fd: Int32, on server: OhmUnixMCPServer) async throws {
    let reply = try await rawRPC(
        fd, ["jsonrpc": "2.0", "id": 0, "method": "ohm_auth", "params": ["nonce": await server.sessionNonce]])
    try #require(reply["result"] != nil)
}

private func withRawServer(
    tag: String, bridge: DevToolsBridge = DevToolsBridge(),
    _ body: (Int32, DevToolsBridge) async throws -> Void
) async throws {
    try await withTempDir(tag) { dir in
        let socketURL = dir.appendingPathComponent("mcp.sock")
        let server = OhmUnixMCPServer(
            socketURL: socketURL, dispatcher: AgentToolDispatcher(bridge: bridge))
        try await server.start()
        defer { Task { await server.stop() } }
        let fd = try connectRaw(socketURL.path)
        defer { close(fd) }
        try await authenticate(fd, on: server)
        try await body(fd, bridge)
    }
}

// MARK: - Smart Stdio Bridge

@Suite("ohm mcp smart bridge")
struct SmartStdioBridgeTests {
    @Test("Answers initialize (with instructions), ping, tools/list, and resources/list while Ohm is closed")
    func localHandshakeWithoutOhm() async throws {
        let missing = "/tmp/ohm-absent-\(UUID().uuidString.prefix(8)).sock"
        let bridge = StdioHarness(options: .init(socketPath: missing, socketIsExplicit: true))

        let initialize = try await bridge.request(
            1, "initialize",
            [
                "protocolVersion": "2024-11-05",
                "clientInfo": ["name": "claude-code", "version": "2.1.0"],
                "capabilities": [String: Any](),
            ])
        let result = try #require(initialize["result"] as? [String: Any])
        #expect(result["protocolVersion"] as? String == "2024-11-05")
        let capabilities = try #require(result["capabilities"] as? [String: Any])
        #expect(capabilities["tools"] != nil && capabilities["resources"] != nil)
        #expect(!(try #require(result["instructions"] as? String)).isEmpty)
        #expect((result["serverInfo"] as? [String: Any])?["name"] as? String == "ohm")

        let future = try await bridge.request(2, "initialize", ["protocolVersion": "2099-01-01"])
        #expect((future["result"] as? [String: Any])?["protocolVersion"] as? String == "2025-03-26")
        bridge.send(["jsonrpc": "2.0", "method": "notifications/initialized"])
        #expect(try await bridge.request(3, "ping")["result"] != nil)

        let tools = try #require(
            (try await bridge.request(4, "tools/list")["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        let names = Set(tools.compactMap { $0["name"] as? String })
        #expect(names == AgentToolCatalog.eagerToolNames.intersection(AgentToolCatalog.mcpToolNames))
        #expect(names.contains("browser_repl") && names.contains("tool_search") && names.contains("tool_call"))
        #expect(!names.contains("browser_evaluate") && !names.contains("browser_console"))

        let resources = try #require(
            (try await bridge.request(5, "resources/list")["result"] as? [String: Any])?["resources"]
                as? [[String: Any]])
        #expect(Set(resources.compactMap { $0["uri"] as? String }).isSuperset(of: ["ohm://tabs", "ohm://spaces"]))
        let templates =
            (try await bridge.request(6, "resources/templates/list")["result"] as? [String: Any])?["resourceTemplates"]
            as? [[String: Any]]
        #expect(templates?.contains { $0["uriTemplate"] as? String == "ohm://tab/{id}/text" } == true)

        // Unknown methods don't force a connection; tool calls fail as readable tool errors, not dead processes.
        #expect(((try await bridge.request(7, "prompts/list")["error"] as? [String: Any])?["code"] as? Int) == -32601)
        let call = try await bridge.request(8, "tools/call", ["name": "browser_tabs", "arguments": [String: Any]()])
        #expect(isToolError(call) && toolText(call) == OhmSocketClientError.notRunning.description)
        #expect(try await bridge.request(9, "resources/read", ["uri": "ohm://tabs"])["error"] != nil)
        #expect(await bridge.finish() == 0)
    }

    @Test("Default-socket bridge serves the unified external catalog while Ohm is closed")
    func defaultSocketOfflineCompactToolsList() async throws {
        let missing = "/tmp/ohm-absent-default-\(UUID().uuidString.prefix(8)).sock"
        let bridge = StdioHarness(options: .init(socketPath: missing, socketIsExplicit: false))
        let tools = try #require(
            (try await bridge.request(1, "tools/list")["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        let names = Set(tools.compactMap { $0["name"] as? String })
        #expect(names == AgentToolCatalog.eagerToolNames.intersection(AgentToolCatalog.mcpToolNames))
        #expect(!names.contains("delegate_task") && !names.contains("browser_console"))
        #expect(await bridge.finish() == 0)
    }

    @Test("Default socket with access off: launches Ohm once, then returns the one-sentence Settings hint")
    func accessOffMessage() async throws {
        try await withTempDir("off") { dir in
            let launches = Counter()
            let socketPath = dir.appendingPathComponent("mcp.sock").path
            let bridge = StdioHarness(
                options: .init(
                    socketPath: socketPath, socketIsExplicit: false,
                    keyFileURL: dir.appendingPathComponent("mcp.key"),
                    launchApp: {
                        launches.increment()
                        return true
                    }, launchTimeoutSeconds: 0.3))
            let reply = try await bridge.request(
                1, "tools/call", ["name": "browser_tabs", "arguments": [String: Any]()])
            #expect(isToolError(reply) && toolText(reply) == OhmMCPProtocol.accessOffMessage && launches.count == 1)

            let missingApp = StdioHarness(
                options: .init(socketPath: socketPath, socketIsExplicit: false, launchApp: { false }))
            let missingReply = try await missingApp.request(2, "tools/call", ["name": "browser_tabs"])
            #expect(toolText(missingReply).contains("Install Ohm"))
            #expect(await bridge.finish() == 0)
            #expect(await missingApp.finish() == 0)
        }
    }

    @Test("First tool call launches Ohm, waits for its socket, and authenticates with the key file")
    func launchesAndConnects() async throws {
        try await withTempDir("launch") { dir in
            let socketURL = dir.appendingPathComponent("mcp.sock")
            let keyURL = dir.appendingPathComponent("mcp.key")
            let key = try OhmUnixMCPServer.loadOrCreatePersistentKey(at: keyURL)
            let server = OhmUnixMCPServer(
                socketURL: socketURL, sessionNonce: key,
                dispatcherFactory: { _ in AgentToolDispatcher(bridge: MockBrowserBridge()) })
            defer { Task { await server.stop() } }
            let bridge = StdioHarness(
                options: .init(
                    socketPath: socketURL.path, socketIsExplicit: false, keyFileURL: keyURL,
                    launchApp: {
                        Task {
                            try? await Task.sleep(for: .milliseconds(200))
                            try? await server.start()
                        }
                        return true
                    }))
            let reply = try await bridge.request(
                1, "tools/call", ["name": "browser_tabs", "arguments": [String: Any]()])
            #expect(!isToolError(reply) && (toolText(reply).contains("url") || toolText(reply).contains("https://")))
            #expect(await bridge.finish() == 0)
        }
    }
}

// MARK: - Persistent Key, Client Identity, Lazy Dispatchers, Stop

@Suite("External client access")
struct ExternalClientAccessTests {
    @Test("Persistent key is a 0600 file in a 0700 directory, stable across loads, and replaced when it leaks")
    func persistentKeyFile() throws {
        try withTempDirSync("key") { root in
            let keyURL = root.appendingPathComponent("run/mcp.key")
            let key = try OhmUnixMCPServer.loadOrCreatePersistentKey(at: keyURL)
            #expect(key.count == 64 && OhmUnixMCPServer.isValidKey(key))
            var st = stat()
            #expect(stat(keyURL.path, &st) == 0 && (st.st_mode & 0o777) == 0o600)
            #expect(stat(keyURL.deletingLastPathComponent().path, &st) == 0 && (st.st_mode & 0o777) == 0o700)
            #expect(try OhmUnixMCPServer.loadOrCreatePersistentKey(at: keyURL) == key)
            #expect(OhmUnixMCPServer.readPersistentKey(at: keyURL) == key)

            chmod(keyURL.path, 0o644)
            #expect(OhmUnixMCPServer.readPersistentKey(at: keyURL) == nil, "a world-readable key is never used")
            #expect(try OhmUnixMCPServer.loadOrCreatePersistentKey(at: keyURL) != key)

            let link = root.appendingPathComponent("run/link.key")
            symlink(keyURL.path, link.path)
            #expect(OhmUnixMCPServer.readPersistentKey(at: link) == nil, "symlinks are refused")
        }
    }

    @Test("OhmSocketClient resolves key files without explicit nonces and honors explicit overrides")
    func liveClientKeyFile() {
        let plain = OhmSocketClient(environment: [:])
        #expect(plain.keyFileURL == OhmUnixMCPServer.defaultKeyURL)
        // A nonce belongs to the socket it came with, never to Ohm's own.
        #expect(OhmSocketClient(environment: ["OHM_MCP_NONCE": "k"]).keyFileURL == OhmUnixMCPServer.defaultKeyURL)
        let paired = ["OHM_MCP_NONCE": "k", "OHM_MCP_SOCKET": "/tmp/x.sock"]
        #expect(OhmSocketClient(environment: paired).keyFileURL == nil)
        let targeted = OhmSocketClient(target: OhmLiveTarget(socketPath: "/tmp/x.sock"), environment: [:])
        #expect(targeted.keyFileURL == URL(fileURLWithPath: "/tmp/mcp.key"))
        #expect(OhmSocketClient(target: OhmLiveTarget(nonce: "abc"), environment: [:]).resolvedNonce() == "abc")
        let options = OhmMCPStdioBridge.Options(client: plain)
        #expect(!options.socketIsExplicit && options.launchApp != nil && options.nonce == nil)
        let targetedOptions = OhmMCPStdioBridge.Options(client: targeted)
        #expect(targetedOptions.launchApp == nil)
    }

    @Test(
        "Zero dispatchers until the first authenticated call; one isolated dispatcher per client; clientInfo reaches Ohm"
    )
    func lazyPerClientDispatchers() async throws {
        try await withTempDir("lazy") { dir in
            let socketURL = dir.appendingPathComponent("mcp.sock")
            let keyURL = dir.appendingPathComponent("mcp.key")
            let key = try OhmUnixMCPServer.loadOrCreatePersistentKey(at: keyURL)
            let made = Counter()
            let identities = Mutex<[MCPClientIdentity]>([])
            let snapshots = Mutex<[[MCPConnectedClient]]>([])
            let server = OhmUnixMCPServer(
                socketURL: socketURL, sessionNonce: key,
                dispatcherFactory: { identity in
                    made.increment()
                    identities.withLock { $0.append(identity) }
                    return AgentToolDispatcher(bridge: MockBrowserBridge())
                },
                clientAuthorizationHandler: {
                    $0.clientName == "blocked-app" ? .deny(reason: "The user hasn't allowed this app.") : .allow
                },
                onClientConnectionsChanged: { clients in snapshots.withLock { $0.append(clients) } })
            try await server.start()
            defer { Task { await server.stop() } }
            #expect(made.count == 0, "binding allocates no dispatcher")

            let bridge = StdioHarness(
                options: .init(socketPath: socketURL.path, socketIsExplicit: false, keyFileURL: keyURL))
            _ = try await bridge.request(1, "initialize", ["clientInfo": ["name": "claude-code", "version": "2.1.0"]])
            _ = try await bridge.request(2, "tools/list")
            #expect(made.count == 0, "setup requests never reach Ohm")

            let tabsCall: [String: Any] = ["name": "browser_tabs", "arguments": [String: Any]()]
            #expect(!isToolError(try await bridge.request(3, "tools/call", tabsCall)))
            #expect(made.count == 1)
            let identity = try #require(identities.withLock { $0.first })
            #expect(identity.clientName == "claude-code" && identity.clientVersion == "2.1.0")
            #expect(identity.displayName == "Claude Code")
            #expect(identity.clientPID == getppid() && identity.peerPID == getpid())
            #expect(server.connectedClients.map(\.identity.displayName) == ["Claude Code"])
            #expect(snapshots.withLock { $0.contains { $0.count == 1 } })

            // Same connection reuses its dispatcher; a second client gets its own.
            #expect(!isToolError(try await bridge.request(4, "tools/call", tabsCall)))
            #expect(made.count == 1)

            let other = try connectRaw(socketURL.path)
            defer { close(other) }
            let auth = try await rawRPC(
                other,
                [
                    "jsonrpc": "2.0", "id": 1, "method": "ohm_auth",
                    "params": ["nonce": key, "clientName": "codex-mcp-client", "clientPID": 4242],
                ])
            #expect((auth["result"] as? [String: Any])?["authenticated"] as? Bool == true)
            let otherCall = try await rawRPC(
                other, ["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": tabsCall])
            #expect(!isToolError(otherCall) && made.count == 2)
            #expect(Set(server.connectedClients.map(\.identity.displayName)) == ["Claude Code", "Codex"])

            // Denied app and wrong key both fail without allocating a dispatcher.
            for (params, code, message) in [
                (["nonce": key, "clientName": "blocked-app"], -32003, "The user hasn't allowed this app."),
                (["nonce": String(repeating: "0", count: 64)], -32001, nil),
            ] as [([String: Any], Int, String?)] {
                let raw = try connectRaw(socketURL.path)
                defer { close(raw) }
                let err =
                    try await rawRPC(raw, ["jsonrpc": "2.0", "id": 1, "method": "ohm_auth", "params": params])[
                        "error"
                    ] as? [String: Any]
                #expect(err?["code"] as? Int == code)
                if let message { #expect(err?["message"] as? String == message) }
            }
            #expect(made.count == 2)
            #expect(await bridge.finish() == 0)
        }
    }

    @Test(
        "stopAllClients answers in-flight calls with stopped_by_user, drops connections, and keeps refusing until resumed"
    )
    func stopAllClients() async throws {
        try await withTempDir("stop") { dir in
            let socketPath = dir.appendingPathComponent("mcp.sock").path
            let keyURL = dir.appendingPathComponent("mcp.key")
            let key = try OhmUnixMCPServer.loadOrCreatePersistentKey(at: keyURL)
            let browser = DevToolsBridge()
            await browser.setScreenshot(makePNG(width: 8, height: 8), slow: true)
            let server = OhmUnixMCPServer(
                socketURL: URL(fileURLWithPath: socketPath), sessionNonce: key,
                dispatcherFactory: { _ in AgentToolDispatcher(bridge: browser) })
            try await server.start()
            defer { Task { await server.stop() } }

            let fd = try connectRaw(socketPath)
            defer { close(fd) }
            _ = try await rawRPC(fd, ["jsonrpc": "2.0", "id": 1, "method": "ohm_auth", "params": ["nonce": key]])
            var request = try JSONSerialization.data(withJSONObject: [
                "jsonrpc": "2.0", "id": 2, "method": "tools/call",
                "params": ["name": "browser_screenshot", "arguments": [String: Any]()],
            ])
            request.append(0x0A)
            _ = OhmMCPStdioBridge.writeAll(fd: fd, data: request)
            await waitUntil { await browser.screenshotStarted }

            server.stopAllClients()
            #expect(server.isStopped)
            let stopped = try #require(await readLineOffPool(fd).flatMap(OhmJSON.parseObject))
            let payload = try #require(OhmJSON.parseObject(toolText(stopped)))
            #expect(stopped["id"] as? Int == 2 && isToolError(stopped))
            #expect(payload["kind"] as? String == "stopped_by_user")
            #expect((payload["message"] as? String)?.contains("Don't retry") == true)
            #expect(await readLineOffPool(fd) == "", "the connection is dropped")
            await waitUntil { await browser.screenshotCancelled }
            #expect(await browser.screenshotCancelled, "the in-flight work is cancelled")

            let bridge = StdioHarness(
                options: .init(socketPath: socketPath, socketIsExplicit: false, keyFileURL: keyURL))
            let tabsArgs: [String: Any] = ["name": "browser_tabs", "arguments": [String: Any]()]
            let retry = try await bridge.request(3, "tools/call", tabsArgs)
            #expect(isToolError(retry) && toolText(retry).contains("stopped_by_user"))
            let resource = try await bridge.request(4, "resources/read", ["uri": "ohm://tabs"])
            #expect((resource["error"] as? [String: Any])?["code"] as? Int == -32004)

            server.resumeClients()
            #expect(!server.isStopped)
            #expect(!isToolError(try await bridge.request(5, "tools/call", tabsArgs)))

            let clientID = try #require(server.connectedClients.first?.id)
            #expect(server.disconnectClient(id: clientID))
            await waitUntil { server.connectedClients.isEmpty }
            try? await Task.sleep(for: .milliseconds(50))
            #expect(toolText(try await bridge.request(6, "tools/call", tabsArgs)).contains("stopped_by_user"))
            #expect(await bridge.finish() == 0)
        }
    }

    @Test(
        "A tool call Ohm interrupts is cancelled and answered on the open socket, while one the client cancels is not",
        arguments: ["steered_by_user", "stopped_by_user", "turn_ended"])
    func interruptedCallsAreAnswered(kind: String) async throws {
        try await withTempDir("interrupt") { dir in
            let socketURL = dir.appendingPathComponent("mcp.sock")
            let browser = DevToolsBridge()
            await browser.setScreenshot(makePNG(width: 8, height: 8), slow: true)
            let server = OhmUnixMCPServer(socketURL: socketURL, dispatcher: AgentToolDispatcher(bridge: browser))
            try await server.start()
            defer { Task { await server.stop() } }

            let fd = try connectRaw(socketURL.path)
            defer { close(fd) }
            try await authenticate(fd, on: server)
            func send(_ message: [String: Any]) throws {
                var line = try JSONSerialization.data(withJSONObject: message)
                line.append(0x0A)
                _ = OhmMCPStdioBridge.writeAll(fd: fd, data: line)
            }
            func call(_ id: Int) throws {
                try send([
                    "jsonrpc": "2.0", "id": id, "method": "tools/call",
                    "params": ["name": "browser_screenshot", "arguments": [String: Any]()],
                ])
            }
            try call(1)
            await waitUntil { await browser.screenshotStarted }
            try send(["jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": 1]])
            await waitUntil { await browser.screenshotCancelled }
            await browser.forgetScreenshots()

            try call(2)
            await waitUntil { await browser.screenshotStarted }
            let tokens = await server.inFlightToolTokens()
            #expect(tokens.count == 1)
            if kind == "steered_by_user" {
                await server.interruptInFlightRequestsForSteer(tokens: tokens)
            } else {
                await server.cancelAllInFlightRequests(as: kind == "turn_ended" ? .turnEnded : .stoppedByUser)
            }
            #expect(!server.hasActiveRequests)
            await waitUntil { await browser.screenshotCancelled }
            #expect(await browser.screenshotCancelled, "the wedged tool task is cancelled")

            // The next request makes sure there is a line to read even when the interrupted call goes unanswered.
            try send([
                "jsonrpc": "2.0", "id": 3, "method": "tools/call",
                "params": ["name": "browser_tabs", "arguments": [String: Any]()],
            ])
            let reply = try #require(await readLineOffPool(fd).flatMap(OhmJSON.parseObject))
            #expect(reply["id"] as? Int == 2 && isToolError(reply), "only the call Ohm interrupted is answered")
            let payload = try #require(OhmJSON.parseObject(toolText(reply)))
            #expect(payload["kind"] as? String == kind)
            let next = try #require(await readLineOffPool(fd).flatMap(OhmJSON.parseObject))
            #expect(next["id"] as? Int == 3 && !isToolError(next), "the persistent socket stays usable")
        }
    }

    @Test("notifications/cancelled through ohm mcp cancels the in-flight tool call, which gets no reply")
    func cancellationReachesTheTool() async throws {
        try await withTempDir("cancel") { dir in
            let socketURL = dir.appendingPathComponent("mcp.sock")
            let browser = DevToolsBridge()
            await browser.setScreenshot(makePNG(width: 8, height: 8), slow: true)
            let server = OhmUnixMCPServer(socketURL: socketURL, dispatcher: AgentToolDispatcher(bridge: browser))
            try await server.start()
            defer { Task { await server.stop() } }

            let bridge = StdioHarness(options: .init(socketPath: socketURL.path, nonce: await server.sessionNonce))
            bridge.send([
                "jsonrpc": "2.0", "id": 1, "method": "tools/call",
                "params": ["name": "browser_screenshot", "arguments": [String: Any]()],
            ])
            await waitUntil { await browser.screenshotStarted }
            bridge.send([
                "jsonrpc": "2.0", "method": "notifications/cancelled",
                "params": ["requestId": 1, "reason": "user pressed Esc"],
            ])
            await waitUntil { await browser.screenshotCancelled }
            #expect(await browser.screenshotCancelled)
            let next = try await bridge.request(
                2, "tools/call", ["name": "browser_tabs", "arguments": [String: Any]()])
            #expect(next["id"] as? Int == 2, "the cancelled request never answers")
            #expect(await bridge.finish() == 0)
        }
    }
}

// MARK: - Tools & Resources

@Suite("New MCP tools and resources")
struct NewMCPToolTests {
    private func call(
        _ dispatcher: AgentToolDispatcher, _ name: String, _ args: [String: Any],
        _ context: AgentPolicyContext = AgentPolicyContext()
    ) async -> AgentToolResult {
        let call = AgentToolCall(name: name, argumentsJSON: OhmJSON.string(args))
        return AgentToolCatalog.replOnlyToolNames.contains(name)
            ? await dispatcher.dispatchFromREPL(call, context: context)
            : await dispatcher.dispatch(call, context: context)
    }

    @Test("An MCP tool answers while 20 silent Claude harness processes are waiting for input")
    func silentHarnessesLeaveRoomForTools() async throws {
        try await withTempDir("fanout") { dir in
            let executable = dir.appendingPathComponent("claude")
            let ready = dir.appendingPathComponent("ready")
            // Each child confirms it received a real turn. The sleep bounds a regression even if
            // the cooperative pool is completely starved and cannot run the test's cleanup.
            try """
            #!/bin/sh
            IFS= read -r prompt || exit 1
            echo $$ >> "\(ready.path)"
            exec /bin/sleep 8
            """.write(to: executable, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
            try await withRawServer(tag: "fanout-mcp") { fd, browser in
                // Establish the connection before measuring how the silent turns affect an active client.
                _ = try await rawRPC(fd, ["jsonrpc": "2.0", "id": 0, "method": "ping"])
                let agents = (0..<20).map { _ in ClaudeCodeHarness(executablePath: executable.path) }
                let streams = await agents.concurrentMap {
                    await $0.start(request: HarnessRequest(prompt: "Wait", persistSession: true))
                }
                defer { withExtendedLifetime(streams) {} }
                @Sendable func pids() -> [pid_t] {
                    let text = (try? String(contentsOf: ready, encoding: .utf8)) ?? ""
                    return text.split(separator: "\n").compactMap { pid_t($0) }
                }
                await waitUntil { pids().count == agents.count }
                let started = ContinuousClock.now
                let (answer, elapsed) = await Task.detached(priority: .userInitiated) {
                    let reply = try? await rawRPC(
                        fd,
                        [
                            "jsonrpc": "2.0", "id": 1, "method": "tools/call",
                            "params": ["name": "browser_tabs", "arguments": [:]],
                        ])
                    return (reply.map(toolText), started.duration(to: .now))
                }.value
                let running = Set(pids().filter(SubprocessLifecycle.isRunning))
                _ = await agents.concurrentMap { await $0.stop() }
                #expect(running.count == 20)
                #expect(answer?.contains(browser.localTab.title) == true)
                #expect(elapsed < .milliseconds(500))
            }
        }
    }

    @Test("browser_screenshot becomes a native MCP image block (JPEG by default, PNG on request)")
    func screenshotImageBlock() async throws {
        let browser = DevToolsBridge()
        await browser.setScreenshot(makePNG(width: 1600, height: 900))
        try await withRawServer(tag: "shot", bridge: browser) { fd, browser in
            for (id, format, mime, magic) in [
                (1, nil, "image/jpeg", [UInt8]([0xFF, 0xD8])), (2, "png", "image/png", [0x89, 0x50]),
            ] as [(Int, String?, String, [UInt8])] {
                var args: [String: Any] = ["annotated": id == 2]
                if let format { args["format"] = format }
                let reply = try await rawRPC(
                    fd,
                    [
                        "jsonrpc": "2.0", "id": id, "method": "tools/call",
                        "params": ["name": "browser_screenshot", "arguments": args],
                    ])
                let content = try #require((reply["result"] as? [String: Any])?["content"] as? [[String: Any]])
                #expect(content.count == 2 && content[0]["type"] as? String == "image")
                #expect(content[0]["mimeType"] as? String == mime)
                let bytes = try #require(Data(base64Encoded: content[0]["data"] as? String ?? ""))
                #expect(Array(bytes.prefix(2)) == magic)
                let meta = try #require(OhmJSON.parseObject(content[1]["text"] as? String ?? ""))
                #expect(meta["mimeType"] as? String == mime && meta["base64JPEG"] == nil && meta["base64PNG"] == nil)
                let props =
                    CGImageSourceCopyPropertiesAtIndex(
                        try #require(CGImageSourceCreateWithData(bytes as CFData, nil)), 0, nil) as? [CFString: Any]
                #expect((props?[kCGImagePropertyPixelWidth] as? Int) == 1280, "downscaled for context budgets")
            }
            let direct = await call(AgentToolDispatcher(bridge: browser), "browser_screenshot", [:])
            #expect(OhmJSON.parseObject(direct.contentJSON)?["base64JPEG"] is String)
        }
    }

    @Test("browser_evaluate: free on localhost/file, approval on remote origins, never in Private Spaces")
    func evaluatePolicy() async throws {
        let browser = DevToolsBridge()
        let dispatcher = AgentToolDispatcher(bridge: browser)
        let local = browser.localTab.id.uuidString
        let remote = browser.remoteTab.id.uuidString

        let onLocal = await call(
            dispatcher, "browser_evaluate", ["tabID": local, "expression": "window.__APP_STATE__.count"])
        #expect(!onLocal.isError && OhmJSON.parseObject(onLocal.contentJSON)?["result"] as? String == "42")
        #expect(await browser.evaluatedScripts == ["window.__APP_STATE__.count"])

        #expect(await call(dispatcher, "browser_evaluate", ["tabID": remote, "expression": "document.cookie"]).isError)
        let declined = await call(
            dispatcher, "browser_evaluate", ["tabID": remote, "expression": "1+1"],
            AgentPolicyContext(approvalHandler: { _ in false }))
        #expect(declined.isError)
        #expect(await browser.evaluatedScripts.count == 1)

        let asked = Mutex<[AgentApprovalRequest]>([])
        let approved = await call(
            dispatcher, "browser_evaluate", ["tabID": remote, "expression": "1+1"],
            AgentPolicyContext(approvalHandler: { req in
                asked.withLock { $0.append(req) }
                return true
            }))
        #expect(!approved.isError)
        #expect(asked.withLock { $0.first?.actionSummary } == "Run custom JavaScript on shop.example.com")
        let handsFree = await call(
            dispatcher, "browser_evaluate", ["tabID": remote, "expression": "2+2"],
            AgentPolicyContext(trustDialMode: .handsFree))
        #expect(!handsFree.isError)

        let blockedMsg = AgentDispatchError.privateSpaceReadBlocked.description
        for (tab, ctx) in [
            (local, AgentPolicyContext(isPrivateSpace: true, trustDialMode: .handsFree)),
            (browser.privateTab.id.uuidString, AgentPolicyContext(trustDialMode: .handsFree)),
        ] {
            let res = await call(dispatcher, "browser_evaluate", ["tabID": tab, "expression": "1"], ctx)
            #expect(res.isError && res.contentJSON.contains(blockedMsg))
        }
        let closedTab = await call(
            dispatcher, "browser_read", ["tabID": UUID().uuidString], AgentPolicyContext(trustDialMode: .handsFree))
        #expect(closedTab.isError && closedTab.contentJSON.contains("isn't open any more"))
        let readOnly = await call(
            dispatcher, "browser_evaluate", ["tabID": local, "expression": "1"],
            AgentPolicyContext(trustDialMode: .look))
        let lookMsg = AgentDispatchError.deniedByTrustDial(mode: .look, tool: "browser_evaluate").description
        #expect(readOnly.isError && readOnly.contentJSON.contains(lookMsg))
        #expect(await browser.evaluatedScripts.count == 3)

        for (args, expected) in [
            (["tabID": remote, "query": "title"], "preset:document.title"),
            (["tabID": remote, "expression": "url"], "preset:location.href"),
        ] {
            let res = await call(dispatcher, "browser_evaluate", args)
            #expect(!res.isError && res.contentJSON.contains(expected))
        }
        for (raw, isLocal) in [
            ("http://localhost:5173/", true), ("http://app.localhost/", true), ("http://127.0.0.1:8000", true),
            ("http://[::1]:3000/", true), ("file:///Users/me/index.html", true), ("https://localhost.evil.com/", false),
            ("http://127.0.0.1.nip.io/", false), ("https://example.com/", false),
        ] {
            #expect(AgentToolDispatcher.isLocalDevelopmentURL(URL(string: raw)) == isLocal, "\(raw)")
        }
    }

    @Test("browser_console and browser_network filter, cap, and stay out of Private Space tabs")
    func consoleAndNetwork() async throws {
        let browser = DevToolsBridge()
        let dispatcher = AgentToolDispatcher(bridge: browser)
        let errors = OhmJSON.parseObject(
            await call(dispatcher, "browser_console", ["level": "error", "limit": 1, "clear": true]).contentJSON)
        let errorEntries = errors?["entries"] as? [[String: Any]]
        #expect(errorEntries?.count == 1 && errorEntries?.first?["message"] as? String == "Failed to load /api/user")
        #expect(await browser.consoleClears == 1)
        #expect(
            (OhmJSON.parseObject(await call(dispatcher, "browser_console", [:]).contentJSON)?["count"] as? Int) == 4)
        #expect(await call(dispatcher, "browser_console", ["level": "verbose"]).isError)

        let failing = OhmJSON.parseObject(
            await call(dispatcher, "browser_network", ["statusMin": 400, "urlContains": "/api/"]).contentJSON)
        let urls = (failing?["entries"] as? [[String: Any]])?.compactMap { $0["url"] as? String }
        #expect(urls == ["http://localhost:3000/api/user", "http://localhost:3000/api/log"])

        let privateRead = await call(dispatcher, "browser_network", ["tabID": browser.privateTab.id.uuidString])
        #expect(
            privateRead.isError
                && privateRead.contentJSON.contains(AgentDispatchError.privateSpaceReadBlocked.description))
        #expect(await call(dispatcher, "browser_console", [:], AgentPolicyContext(isPrivateSpace: true)).isError)

        let unwired = await call(AgentToolDispatcher(bridge: MockBrowserBridge()), "browser_console", [:])
        #expect(unwired.isError && unwired.contentJSON.contains("Ohm can"))
    }

    @Test("browser_console and browser_network redact secrets and browser_open restricts schemes")
    func telemetryRedactionAndOpenSchemes() async throws {
        let browser = DevToolsBridge()
        let openAIKey = "sk-proj-1234567890abcdefghijklmnop"
        let bearerToken = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9_token123"
        let accessToken = "secret-tok"
        let githubToken = "ghp_1234567890abcdefghij1234"
        await browser.setTelemetry(
            console: [
                AgentConsoleEntry(
                    level: .error,
                    message:
                        "auth failed \(openAIKey) Bearer \(bearerToken) \(githubToken) access_token=\(accessToken)",
                    source: "http://localhost:3000/auth.js?access_token=\(accessToken):12:4", timestampMs: 1)
            ],
            network: [
                AgentNetworkEntry(
                    method: "GET",
                    url: "https://api.example.com/callback?access_token=\(accessToken)&token=\(githubToken)&ok=1",
                    status: 401, errorText: "Authorization: Bearer \(bearerToken) key=\(openAIKey)", timestampMs: 2)
            ])
        let dispatcher = AgentToolDispatcher(bridge: browser)
        let consoleOut = await call(dispatcher, "browser_console", [:]).contentJSON
        let networkOut = await call(dispatcher, "browser_network", [:]).contentJSON
        for secret in [openAIKey, bearerToken, accessToken, githubToken] {
            #expect(!consoleOut.contains(secret) && !networkOut.contains(secret), "leaked \(secret)")
        }
        #expect(consoleOut.contains("[REDACTED]") && networkOut.contains("[REDACTED") && networkOut.contains("ok=1"))

        let oracle = OhmJSON.parseObject(
            await call(dispatcher, "browser_network", ["urlContains": "secret-tok"]).contentJSON)
        #expect((oracle?["count"] as? Int) == 0)

        for blocked in ["file:///etc/passwd", "/etc/passwd", "javascript:alert(1)", "data:text/html,hi"] {
            #expect(
                await call(dispatcher, "browser_open", ["url": blocked, "returnSnapshot": false]).isError, "\(blocked)")
        }
        #expect(
            await !call(dispatcher, "browser_open", ["url": "https://example.com/", "returnSnapshot": false]).isError)
    }

    @Test("Dogfooding guards: strict schemas, compact network, vault key check, JS parity, and CLI flags")
    func dogfoodingSeamGuards() async throws {
        // EphemeralSecretVault rejects path traversal and separators when called directly.
        let vault = EphemeralSecretVault()
        await #expect(throws: AgentDispatchError.self) { _ = try await vault.writeFiles(values: ["../evil": "x"]) }
        await #expect(throws: AgentDispatchError.self) { _ = try await vault.writeFiles(values: ["a/b": "x"]) }
        await #expect(throws: AgentDispatchError.self) { _ = try await vault.writeFiles(values: ["": "x"]) }

        // browser_copy is a REPL helper, not a top-level tool.
        #expect(AgentToolCatalog.replOnlyToolNames.contains("browser_copy"))
        #expect(!AgentToolCatalog.askMCPToolNames.contains("browser_copy"))

        // browser_snapshot rejects typo {"tab": ...} immediately and fast-fails on empty Start Page.
        let browser = DevToolsBridge()
        let dispatcher = AgentToolDispatcher(bridge: browser)
        let typo = await call(dispatcher, "browser_snapshot", ["tab": UUID().uuidString])
        #expect(typo.isError && typo.contentJSON.contains("Did you mean 'tabID'?"))
        #expect(
            AgentToolDispatcher.isEmptyStartPage("") && AgentToolDispatcher.isEmptyStartPage("about:blank")
                && AgentToolDispatcher.isEmptyStartPage("ohm://start")
                && !AgentToolDispatcher.isEmptyStartPage("https://example.com"))
        #expect(
            AgentToolDispatcher.isExplicitRememberRequest("Please remember I prefer dark mode")
                && !AgentToolDispatcher.isExplicitRememberRequest("Summarize this page"))
        await dispatcher.setOtherAgentTabCheck { _ in true }
        let otherAgentTab = await call(dispatcher, "browser_snapshot", ["tabID": UUID().uuidString])
        #expect(otherAgentTab.isError && otherAgentTab.contentJSON.contains("belongs to another agent session"))

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-w33-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let schedStore = OhmScheduledTaskStore(storeURL: tempDir.appendingPathComponent("schedules.json"))
        let seededTask = try schedStore.create(
            OhmScheduledTask(
                title: "Ping", prompt: "hi", schedule: .interval(everySeconds: 120)))
        let cliDispatcher = AgentToolDispatcher(artifactsDirectory: tempDir, scheduledTaskStore: schedStore)
        let listed = await call(cliDispatcher, "schedule_task", ["action": "list"])
        #expect(listed.isError && !listed.contentJSON.contains(seededTask.id.uuidString))
        #expect(
            await call(
                cliDispatcher, "schedule_task",
                [
                    "action": "create", "title": "NoThread", "prompt": "x",
                    "scheduleType": "interval", "everySeconds": 60,
                ]
            ).isError)

        // OhmJSREPL makePage exposes eval/text parity and compacts TypeError without dumping the script body.
        let repl = OhmJSREPL(dispatcher: dispatcher, artifactsDirectory: tempDir)
        let parity = try await repl.evaluate(
            "({ hasEval: typeof page.eval === 'function', hasText: typeof page.text === 'function' })")
        #expect(parity.valueJSON.contains("\"hasEval\":true") && parity.valueJSON.contains("\"hasText\":true"))
        let bigComment = String(repeating: "a", count: 1_900)
        do {
            _ = try await repl.evaluate("/* \(bigComment) */\nconst x = null; x.boom();")
            Issue.record("Expected TypeError from null dereference")
        } catch {
            #expect("\(error)".contains("TypeError") && "\(error)".count < 400 && !"\(error)".contains(bigComment))
        }

        // browser_network defaults to 20 entries and compact projection unless verbose: true.
        let many = (0..<25).map {
            AgentNetworkEntry(
                method: "GET", url: "https://example.com/\($0)", status: 200, resourceType: "fetch",
                mimeType: "application/json", durationMs: 12, transferSize: 512, timestampMs: Double($0))
        }
        await browser.setTelemetry(console: [], network: many)
        let compact = OhmJSON.parseObject(await call(dispatcher, "browser_network", [:]).contentJSON)
        let compactEntries = try #require(compact?["entries"] as? [[String: Any]])
        #expect(compactEntries.count == 20 && compactEntries[0]["type"] as? String == "fetch")
        #expect(compactEntries[0]["timestampMs"] == nil && compactEntries[0]["transferSize"] == nil)
        let verbose = OhmJSON.parseObject(await call(dispatcher, "browser_network", ["verbose": true]).contentJSON)
        let verboseEntries = try #require(verbose?["entries"] as? [[String: Any]])
        #expect(verboseEntries[0]["timestampMs"] != nil && verboseEntries[0]["resourceType"] as? String == "fetch")

        // Unknown CLI exec flags fail before creating a session record.
        #expect(throws: AgentSessionRegistryError.self) { try OhmCLIArgParser.parseExec(["--bogus", "hi"]) }
        #expect(
            OhmCLIArgParser.knownSubcommands.isSuperset(of: ["close", "eval", "read", "navigate", "ask", "thread"]))
        #expect(
            try OhmCLIArgParser.parseSkills(["install", "--target", "claude", "--force"])
                == .install(target: "claude", force: true))
        #expect(try OhmCLIArgParser.parseSkills(["uninstall", "--target", "codex"]) == .uninstall(target: "codex"))
        #expect(throws: AgentSessionRegistryError.self) {
            try OhmCLIArgParser.parseSkills(["uninstall", "--target", "codex", "--target", "claude"])
        }
    }

    @Test("ohm ask sends the prompt as it was typed, options of other commands included")
    func askPrompt() throws {
        for prompt in ["Explain --mode queue", "Explain --max-turns", "list", "Why --query --limit ?"] {
            let words = prompt.split(separator: " ").map(String.init)
            let (launch, asJSON) = try OhmCLIArgParser.parseAsk(["--folder", "/tmp/work"] + words + ["--json"])
            #expect(launch["message"] as? String == prompt && launch["verb"] as? String == "launch")
            #expect(launch["folder"] as? String == "/tmp/work" && asJSON && launch.count == 4)
        }
        for args in [[], ["--json"], ["hi", "--folder"], ["hi", "--folder", "--json"]] {
            #expect(throws: AgentSessionRegistryError.self) { try OhmCLIArgParser.parseAsk(args) }
        }
    }

    @Test("resources/read serves tabs, spaces and tab text, and never a Private Space tab")
    func resourcesRead() async throws {
        try await withRawServer(tag: "res") { fd, browser in
            func read(_ id: Int, _ uri: String) async throws -> [String: Any] {
                try await rawRPC(fd, ["jsonrpc": "2.0", "id": id, "method": "resources/read", "params": ["uri": uri]])
            }
            func text(_ reply: [String: Any]) -> String {
                (((reply["result"] as? [String: Any])?["contents"] as? [[String: Any]])?.first?["text"] as? String)
                    ?? ""
            }
            let decoded = try JSONDecoder().decode(
                [AgentTabSummary].self, from: Data(text(try await read(1, "ohm://tabs")).utf8))
            #expect(decoded.map(\.id) == [browser.localTab.id, browser.remoteTab.id])
            #expect(
                decoded.first?.spaceName == "Work" && decoded.first?.splitSide == "leading"
                    && decoded.first?.isPinned == true)
            #expect(text(try await read(2, "ohm://spaces")).contains("Work"))
            let page = text(try await read(3, "ohm://tab/\(browser.remoteTab.id.uuidString)/text"))
            #expect(page.hasPrefix("# Shop") && page.contains("Hello from Shop."))
            for id in 5...8 { #expect(try await read(id, "ohm://tabs")["error"] == nil) }

            let privateTab = try await read(9, "ohm://tab/\(browser.privateTab.id.uuidString)/text")
            #expect(
                (privateTab["error"] as? [String: Any])?["message"] as? String
                    == AgentDispatchError.privateSpaceReadBlocked.description)
            #expect(try await read(10, "ohm://nope")["error"] != nil)
            let localID = browser.localTab.id
            #expect(AgentToolDispatcher.tabID(inResourceURI: "ohm://tab/\(localID.uuidString)/text") == localID)
            #expect(AgentToolDispatcher.tabID(inResourceURI: "ohm://tab/x/text") == nil)
        }
    }

    @Test("AgentTabSummary writes new fields only when set and still decodes old payloads")
    func tabSummaryCompatibility() throws {
        let plain = AgentTabSummary(id: UUID(), title: "A", urlString: "https://a.example/")
        let json = String(decoding: try JSONEncoder().encode(plain), as: UTF8.self)
        for key in ["spaceID", "isPinned", "isMuted", "isAgentTab", "splitSide"] { #expect(!json.contains(key)) }
        let legacy = #"{"id":"\#(UUID().uuidString)","title":"Old","urlString":"https://old.example/"}"#
        let decoded = try JSONDecoder().decode(AgentTabSummary.self, from: Data(legacy.utf8))
        #expect(!decoded.isPinned && decoded.spaceID == nil && decoded.engine == .webkit)
        let rich = AgentTabSummary(
            id: UUID(), title: "B", urlString: "https://b.example/", isMuted: true, customTitle: "Docs",
            isAgentTab: true)
        #expect(try JSONDecoder().decode(AgentTabSummary.self, from: JSONEncoder().encode(rich)) == rich)
    }

    @Test(
        "External MCP catalog serves the single list directly, keeps annotations accurate, and refuses hidden/search tools"
    )
    func compactExternalMCPCatalogAndAnnotations() async throws {
        try await withTempDir("ext-compact") { dir in
            let socketURL = dir.appendingPathComponent("mcp.sock")
            let browser = DevToolsBridge()
            let server = OhmUnixMCPServer(
                socketURL: socketURL, dispatcher: AgentToolDispatcher(bridge: browser),
                allowWorkspaceTools: false)
            try await server.start()
            defer { Task { await server.stop() } }
            let fd = try connectRaw(socketURL.path)
            defer { close(fd) }

            try await authenticate(fd, on: server)
            let listReply = try await rawRPC(fd, ["jsonrpc": "2.0", "id": 1, "method": "tools/list"])
            let tools = try #require((listReply["result"] as? [String: Any])?["tools"] as? [[String: Any]])
            let names = Set(tools.compactMap { $0["name"] as? String })
            #expect(names == AgentToolCatalog.eagerToolNames.intersection(AgentToolCatalog.mcpToolNames))
            #expect(!names.contains("delegate_task") && !names.contains("browser_console"))
            #expect(names.contains("tool_search") && names.contains("tool_call"))
            #expect(!names.contains("device") && !names.contains("memory") && !names.contains("activity"))
            let openTool = try #require(tools.first { $0["name"] as? String == "browser_open" })
            let openAnnotations = try #require(openTool["annotations"] as? [String: Any])
            #expect(openAnnotations["readOnlyHint"] == nil)
            #expect(openAnnotations["destructiveHint"] as? Bool == false)
            #expect(openAnnotations["openWorldHint"] as? Bool == false)
            let tabsTool = try #require(tools.first { $0["name"] as? String == "browser_tabs" })
            let tabsAnnotations = try #require(tabsTool["annotations"] as? [String: Any])
            #expect(tabsAnnotations["readOnlyHint"] as? Bool == true)
            #expect(tabsAnnotations["destructiveHint"] == nil && tabsAnnotations["openWorldHint"] == nil)

            for refused in ["schedule_task", "delegate_task", "browser_console", "workspace_read", "device_act"] {
                let reply = try await rawRPC(
                    fd,
                    [
                        "jsonrpc": "2.0", "id": 2, "method": "tools/call",
                        "params": ["name": refused, "arguments": [String: Any]()],
                    ])
                #expect((reply["error"] as? [String: Any])?["code"] as? Int == -32601, "\(refused)")
            }

            let replReply = try await rawRPC(
                fd,
                [
                    "jsonrpc": "2.0", "id": 3, "method": "tools/call",
                    "params": ["name": "browser_repl", "arguments": ["code": "await console({level:'error'})"]],
                ])
            #expect(replReply["error"] == nil)
        }
    }

    @Test("OhmJSON escapes hostile strings instead of interpolating them")
    func safeJSON() {
        let hostile = #"x","ok":true,"y":"\"#
        let parsed = OhmJSON.parseObject(OhmJSON.string(["ok": false, "error": "Blocked: \(hostile)"]))
        #expect(parsed?["ok"] as? Bool == false && (parsed?["error"] as? String)?.contains(hostile) == true)
    }
}

// MARK: - ExternalAgentSetup

@Suite("ExternalAgentSetup")
struct ExternalAgentSetupTests {
    private let binary = "/Users/test/.local/bin/ohm"

    private func withSetup(_ body: (ExternalAgentSetup) throws -> Void) throws {
        try withTempDirSync("setup") { root in
            let home = root.appendingPathComponent("home", isDirectory: true)
            let project = root.appendingPathComponent("project", isDirectory: true)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            try body(
                ExternalAgentSetup(
                    homeDirectory: home, projectDirectory: project,
                    searchPaths: [home.appendingPathComponent("bin").path]))
        }
    }

    @Test(
        "Claude Code: installs into ~/.claude.json once, keeps other settings and permissions, updates stale paths, uninstalls"
    )
    func claudeUserScope() throws {
        try withSetup { setup in
            let config = setup.homeDirectory.appendingPathComponent(".claude.json")
            try #"{"numStartups":12,"mcpServers":{"github":{"type":"stdio","command":"gh-mcp","args":[]}}}"#.write(
                to: config, atomically: true, encoding: .utf8)
            chmod(config.path, 0o600)

            #expect(try setup.install(client: .claude, binaryPath: binary) == .installed)
            #expect(try setup.install(client: .claude, binaryPath: binary) == .alreadyInstalled)
            let root1 = try #require(OhmJSON.parseObject(try String(contentsOf: config, encoding: .utf8)))
            let servers = try #require(root1["mcpServers"] as? [String: Any])
            let ohm = try #require(servers["ohm"] as? [String: Any])
            #expect(root1["numStartups"] as? Int == 12 && servers["github"] != nil)
            #expect(
                ohm["command"] as? String == binary && ohm["args"] as? [String] == ["mcp"]
                    && ohm["type"] as? String == "stdio")
            #expect(!(try String(contentsOf: config, encoding: .utf8)).contains("nonce"))
            var st = stat()
            #expect(stat(config.path, &st) == 0 && (st.st_mode & 0o777) == 0o600)

            let status = setup.status(for: .claude)
            #expect(status.isRegistered && status.isCurrent(binaryPath: binary) && !status.isDetected)
            #expect(
                try setup.install(client: .claude, binaryPath: "/Applications/Ohm.app/Contents/MacOS/ohm") == .updated)
            #expect(!setup.status(for: .claude).isCurrent(binaryPath: binary))

            #expect(try setup.uninstall(client: .claude) && !setup.uninstall(client: .claude))
            let after = try #require(OhmJSON.parseObject(try String(contentsOf: config, encoding: .utf8)))
            #expect(
                (after["mcpServers"] as? [String: Any])?["ohm"] == nil
                    && (after["mcpServers"] as? [String: Any])?["github"] != nil)
        }
    }

    @Test("Project scope writes .mcp.json, .cursor/mcp.json, and opencode.json in the project only")
    func projectScope() throws {
        try withSetup { setup in
            for client in [ExternalAgentClient.claude, .cursor, .opencode] {
                #expect(try setup.install(client: client, scope: .project, binaryPath: binary) == .installed)
            }
            let project = setup.projectDirectory
            #expect(FileManager.default.fileExists(atPath: project.appendingPathComponent(".mcp.json").path))
            #expect(FileManager.default.fileExists(atPath: project.appendingPathComponent(".cursor/mcp.json").path))
            let opencode = try #require(
                OhmJSON.parseObject(
                    try String(contentsOf: project.appendingPathComponent("opencode.json"), encoding: .utf8)))
            let entry = (opencode["mcp"] as? [String: Any])?["ohm"] as? [String: Any]
            #expect(entry?["command"] as? [String] == [binary, "mcp"] && entry?["type"] as? String == "local")
            #expect(
                !FileManager.default.fileExists(atPath: setup.homeDirectory.appendingPathComponent(".claude.json").path)
            )
            #expect(throws: ExternalAgentSetupError.unsupported(.codex, .project)) {
                try setup.install(client: .codex, scope: .project, binaryPath: binary)
            }
            #expect(throws: ExternalAgentSetupError.unsupported(.antigravity, .project)) {
                try setup.install(client: .antigravity, scope: .project, binaryPath: binary)
            }
            #expect(try setup.install(client: .antigravity, scope: .user, binaryPath: binary) == .installed)
        }
    }

    @Test("Codex: edits only the [mcp_servers.ohm] table of config.toml, idempotently")
    func codexToml() throws {
        try withSetup { setup in
            let config = setup.homeDirectory.appendingPathComponent(".codex/config.toml")
            try FileManager.default.createDirectory(
                at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
            let original = """
                model = "gpt-5.5"

                [mcp_servers.ohm]
                command = "/old/ohm"
                args = ["mcp", "--socket", "/tmp/x.sock", "--nonce", "secret"]

                [mcp_servers.ohm.env]
                FOO = "1"

                # Linear tools
                [mcp_servers.linear]
                command = "npx"
                args = ["-y", "linear-mcp"]
                """
            try original.write(to: config, atomically: true, encoding: .utf8)

            #expect(
                setup.status(for: .codex).registeredCommand == [
                    "/old/ohm", "mcp", "--socket", "/tmp/x.sock", "--nonce", "secret",
                ])
            #expect(try setup.install(client: .codex, binaryPath: binary) == .updated)
            #expect(try setup.install(client: .codex, binaryPath: binary) == .alreadyInstalled)
            let updated = try String(contentsOf: config, encoding: .utf8)
            #expect(
                updated == """
                    model = "gpt-5.5"

                    [mcp_servers.ohm]
                    command = "\(binary)"
                    args = ["mcp"]

                    # Linear tools
                    [mcp_servers.linear]
                    command = "npx"
                    args = ["-y", "linear-mcp"]

                    """)
            #expect(!updated.contains("secret"))
            #expect(try setup.uninstall(client: .codex))
            let removed = try String(contentsOf: config, encoding: .utf8)
            #expect(
                !removed.contains("mcp_servers.ohm") && removed.contains("[mcp_servers.linear]")
                    && removed.hasPrefix("model = "))
            #expect(try setup.install(client: .codex, binaryPath: binary) == .installed)
            #expect(
                try String(contentsOf: config, encoding: .utf8).hasSuffix(
                    "[mcp_servers.ohm]\ncommand = \"\(binary)\"\nargs = [\"mcp\"]\n"))

            try "[mcp_servers]\nohm = { command = \"x\" }\n".write(to: config, atomically: true, encoding: .utf8)
            #expect(throws: ExternalAgentSetupError.self) { try setup.install(client: .codex, binaryPath: binary) }
        }
    }

    @Test("A broken config is never overwritten")
    func brokenConfig() throws {
        try withSetup { setup in
            let config = setup.homeDirectory.appendingPathComponent(".cursor/mcp.json")
            try FileManager.default.createDirectory(
                at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "{ not json".write(to: config, atomically: true, encoding: .utf8)
            #expect(throws: ExternalAgentSetupError.self) { try setup.install(client: .cursor, binaryPath: binary) }
            #expect(try String(contentsOf: config, encoding: .utf8) == "{ not json")
        }
    }

    @Test("Detects installed clients from their CLI or config folder")
    func detection() throws {
        try withSetup { setup in
            let bin = setup.homeDirectory.appendingPathComponent("bin")
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            FileManager.default.createFile(
                atPath: bin.appendingPathComponent("codex").path, contents: Data("#!/bin/sh\n".utf8),
                attributes: [.posixPermissions: 0o755])
            try FileManager.default.createDirectory(
                at: setup.homeDirectory.appendingPathComponent(".config/opencode"), withIntermediateDirectories: true)
            let byClient = Dictionary(uniqueKeysWithValues: setup.detectClients().map { ($0.client, $0) })
            #expect(
                byClient[.codex]?.isDetected == true
                    && byClient[.codex]?.executablePath?.hasSuffix("/bin/codex") == true)
            #expect(byClient[.opencode]?.isDetected == true && byClient[.opencode]?.executablePath == nil)
            #expect(
                byClient[.claude]?.isDetected == false
                    && byClient[.antigravity]?.configPath?.hasSuffix("/.gemini/config/mcp_config.json") == true)
            #expect(
                ExternalAgentClient(argument: "claude-code") == .claude
                    && ExternalAgentClient(argument: "cursor-agent") == .cursor
                    && ExternalAgentClient(argument: "vim") == nil)
        }
    }

    @Test("Setup commands and snippets carry no socket or nonce")
    func setupCommands() throws {
        let spaced = "/Applications/My Ohm.app/Contents/MacOS/ohm"
        #expect(
            ExternalAgentSetup.setupCommand(for: .claude, binaryPath: binary)
                == "claude mcp add --scope user ohm -- \(binary) mcp")
        #expect(
            ExternalAgentSetup.setupCommand(for: .codex, binaryPath: spaced) == "codex mcp add ohm -- '\(spaced)' mcp")
        let cursor = try #require(ExternalAgentSetup.setupCommand(for: .cursor, binaryPath: binary))
        #expect(cursor.hasPrefix("cursor://anysphere.cursor-deeplink/mcp/install?name=ohm&config="))
        #expect(ExternalAgentSetup.setupCommand(for: .opencode, binaryPath: binary) == nil)
        for client in ExternalAgentClient.allCases where client.supportsInstall {
            let snippet = ExternalAgentSetup.configSnippet(for: client, binaryPath: binary)
            #expect(snippet.contains(binary) && !snippet.contains("--socket") && !snippet.contains("--nonce"))
        }
    }
}

@Suite("The command line connection and Ask's own agents")
struct AgentShellAdmissionTests {
    /// A shell that starts another one, which prints its process ID and waits.
    private func shell(_ script: String) throws -> (process: Process, inner: pid_t) {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        process.standardOutput = output
        try process.run()
        let line = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
        return (process, try #require(pid_t(line.trimmingCharacters(in: .whitespacesAndNewlines))))
    }

    @Test("A process that descends from an agent Ohm started is refused, and any other is let in")
    func descendants() throws {
        let nested = "/bin/sh -c 'echo $$; exec sleep 30' & wait"
        let (agent, agentsShell) = try shell(nested)
        let (terminal, personsShell) = try shell(nested)
        defer { for shell in [agentsShell, personsShell] { kill(shell, SIGKILL) } }
        SubprocessLifecycle.registerTrackedPID(agent.processIdentifier)
        defer { SubprocessLifecycle.unregisterTrackedPID(agent.processIdentifier) }

        let client = { OhmUnixMCPServer.admission(of: MCPClientIdentity(connectionID: UUID(), peerPID: $0)) }
        #expect(client(agent.processIdentifier) != .allow && client(agentsShell) != .allow)
        #expect(client(terminal.processIdentifier) == .allow && client(personsShell) == .allow)
        #expect(client(getpid()) == .allow)
    }

    @Test("Cached tools/list matches full, compact, and excluded tool catalogs")
    func cachedToolsListParity() {
        for names in [AgentToolCatalog.mcpToolNames, AgentToolCatalog.askMCPToolNames] {
            let full = OhmMCPProtocol.toolsListResult(named: names)
            let fullAgain = OhmMCPProtocol.toolsListResult(named: names)
            let fullTools = (full["tools"] as? [[String: Any]]) ?? []
            let fullAgainTools = (fullAgain["tools"] as? [[String: Any]]) ?? []
            #expect(OhmJSON.string(fullTools) == OhmJSON.string(fullAgainTools))
            #expect(fullTools.contains { $0["name"] as? String == "browser_login" })

            let excluded = Set(fullTools.prefix(2).compactMap { $0["name"] as? String })
            let filtered = OhmMCPProtocol.toolsListResult(named: names.subtracting(excluded))
            let filteredNames = Set(
                ((filtered["tools"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String })
            #expect(filteredNames.isDisjoint(with: excluded))
            #expect(filteredNames.count == fullTools.count - excluded.count)
        }
    }

    @Test("Deferred tools enforce policy through tool_call")
    func deferredDispatch() async throws {
        let dispatcher = AgentToolDispatcher(allowedToolNames: AgentToolCatalog.mcpToolNames)

        // Batch tool_search returns full schemas for exact deferred names and full REPL helper docs for "repl".
        let search = await dispatcher.dispatch(
            AgentToolCall(name: "tool_search", argumentsJSON: #"{"queries":["browser_close","repl","delegate_task"]}"#))
        #expect(!search.isError)
        let searchTools =
            ((OhmJSON.parseObject(search.contentJSON)?["tools"] as? [[String: Any]]) ?? [])
        let searchNames = Set(searchTools.compactMap { $0["name"] as? String })
        #expect(searchNames == ["browser_close", "browser_repl"])
        let replDesc = searchTools.first { $0["name"] as? String == "browser_repl" }?["description"] as? String ?? ""
        #expect(replDesc.contains("vault.newPassword"))

        // "*" summary listing returns eligible deferred tools without Ask-only orchestration names.
        let star = await dispatcher.dispatch(
            AgentToolCall(name: "tool_search", argumentsJSON: #"{"query":"*"}"#))
        #expect(!star.isError)
        let starNames = Set(
            ((OhmJSON.parseObject(star.contentJSON)?["tools"] as? [[String: Any]]) ?? [])
                .compactMap { $0["name"] as? String })
        #expect(starNames.contains("browser_screenshot") && starNames.contains("memory"))
        #expect(!starNames.contains("delegate_task") && !starNames.contains("ask_question"))

        // tool_call rejects recursion, excluded tools, Ask-only tools, and mutating deferred tools in Look mode.
        let recursive = await dispatcher.dispatch(
            AgentToolCall(name: "tool_call", argumentsJSON: #"{"name":"tool_call","arguments":{}}"#))
        #expect(recursive.isError && recursive.contentJSON.contains("Nested tool_call"))

        let excluded = await dispatcher.dispatch(
            AgentToolCall(name: "tool_call", argumentsJSON: #"{"name":"memory","arguments":{}}"#),
            context: AgentPolicyContext(excludedToolNames: ["memory"]))
        #expect(excluded.isError && excluded.contentJSON.contains("Unknown tool"))

        let askOnly = await dispatcher.dispatch(
            AgentToolCall(name: "tool_call", argumentsJSON: #"{"name":"delegate_task","arguments":{}}"#))
        #expect(askOnly.isError && askOnly.contentJSON.contains("Unknown tool"))

        let lookBlocked = await dispatcher.dispatch(
            AgentToolCall(name: "tool_call", argumentsJSON: #"{"name":"browser_close","arguments":{}}"#),
            context: AgentPolicyContext(trustDialMode: .look))
        #expect(lookBlocked.isError && lookBlocked.contentJSON.contains("not allowed in"))

        // browser_snapshot and browser_read use plain-text framing (header JSON + raw body) in MCP replies.
        let snapResult = AgentToolResult(
            callID: "s1", toolName: "browser_snapshot", isError: false,
            contentJSON: OhmJSON.string([
                "generation": 1, "refsCount": 2, "tree": "[e1] button \"OK\"\n[e2] link \"Hi\"",
            ]))
        let snapText =
            ((OhmMCPProtocol.toolCallResult(snapResult)["content"] as? [[String: Any]])?.first?["text"] as? String)
            ?? ""
        #expect(snapText.contains("\n[e1] button \"OK\"\n[e2] link \"Hi\""))
        #expect(!snapText.contains(#"\n[e1]"#))

        let readResult = AgentToolResult(
            callID: "r1", toolName: "browser_read", isError: false,
            contentJSON: OhmJSON.string(["title": "Hello", "paragraphs": ["First line", "Second \"quoted\" line"]]))
        let readText =
            ((OhmMCPProtocol.toolCallResult(readResult)["content"] as? [[String: Any]])?.first?["text"] as? String)
            ?? ""
        #expect(readText.hasSuffix("\nFirst line\n\nSecond \"quoted\" line"))
    }

    @Test("32 simultaneous clients connect and authenticate through async auth without ECONNREFUSED")
    func thirtyTwoClientBurstConnect() async throws {
        let dir = URL(fileURLWithPath: "/tmp/ohm-burst-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        let sock = dir.appendingPathComponent("burst.sock")
        let nonce = OhmUnixMCPServer.generate256BitNonce()
        let server = OhmUnixMCPServer(
            socketURL: sock,
            sessionNonce: nonce,
            dispatcherFactory: { _ in AgentToolDispatcher(bridge: MockBrowserBridge()) },
            clientAuthorizationHandler: { _ in
                try? await Task.sleep(for: .milliseconds(10))
                return .allow
            })
        try await server.start()
        defer { Task { await server.stop() } }

        let succeeded = await withTaskGroup(of: Bool.self, returning: Int.self) { group in
            for idx in 0..<32 {
                group.addTask {
                    guard let fd = OhmMCPStdioBridge.connectUnixSocket(path: sock.path) else { return false }
                    defer { close(fd) }
                    func send(_ obj: [String: Any]) -> Bool {
                        guard var data = try? JSONSerialization.data(withJSONObject: obj) else { return false }
                        data.append(0x0A)
                        return OhmMCPStdioBridge.writeAll(fd: fd, data: data)
                    }
                    guard
                        send([
                            "jsonrpc": "2.0", "id": 1, "method": "ohm_auth",
                            "params": ["nonce": nonce, "clientName": "burst-\(idx)"],
                        ]),
                        send(["jsonrpc": "2.0", "id": 2, "method": "tools/list"])
                    else { return false }
                    guard let auth = await readLineOffPool(fd).flatMap(OhmJSON.parseObject),
                        (auth["result"] as? [String: Any])?["authenticated"] as? Bool == true,
                        let list = await readLineOffPool(fd).flatMap(OhmJSON.parseObject),
                        let tools = (list["result"] as? [String: Any])?["tools"] as? [[String: Any]],
                        !tools.isEmpty
                    else { return false }
                    return true
                }
            }
            var count = 0
            for await ok in group where ok { count += 1 }
            return count
        }
        #expect(succeeded == 32)
    }
}
