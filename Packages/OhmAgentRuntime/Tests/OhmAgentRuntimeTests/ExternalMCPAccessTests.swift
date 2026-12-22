import Darwin
import Foundation
import ImageIO
import OhmCore
import Synchronization
import Testing

@testable import OhmAgentRuntime

// MARK: - Test Doubles

/// A bridge with a localhost dev tab, a remote tab, and a Private Space tab, recording every new-tool call.
private actor DevToolsBridge: OhmBrowserBridge {
    nonisolated let workSpace = AgentSpaceSummary(id: UUID(), name: "Work", isActive: true, tabCount: 2)
    nonisolated let localTab: AgentTabSummary
    nonisolated let remoteTab: AgentTabSummary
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
            spaceID: workSpace.id, spaceName: "Work", splitSide: "leading", isPinned: true
        )
        remoteTab = AgentTabSummary(id: UUID(), title: "Shop", urlString: "https://shop.example.com/")
    }

    func setTelemetry(console: [AgentConsoleEntry], network: [AgentNetworkEntry]) {
        consoleOverride = console
        networkOverride = network
    }
    func setScreenshot(_ data: Data, slow: Bool = false) {
        screenshotPNG = data
        slowScreenshots = slow
    }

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
    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?) async throws
        -> AgentSnapshotResult
    {
        AgentSnapshotResult(
            tree: "[e1] button \"Save\"", diff: "", generation: 1, url: localTab.urlString, title: "Dev", refsCount: 1)
    }
    func readPage(tabID: UUID) async throws -> AgentPageReadResult {
        let tab = await listTabs(includePrivate: true).first { $0.id == tabID }
        return AgentPageReadResult(
            title: tab?.title ?? "", url: tab?.urlString ?? "", paragraphs: ["Hello from \(tab?.title ?? "?")."],
            links: [])
    }
    func act(tabID: UUID, ref: String, action: String, text: String?) async throws -> AgentActResult {
        AgentActResult(ok: true, ref: ref, action: action)
    }
    func screenshot(tabID: UUID, annotated: Bool) async throws -> Data {
        if slowScreenshots {
            screenshotStarted = true
            do {
                try await Task.sleep(for: .seconds(30))
            } catch {
                screenshotCancelled = true
                throw error
            }
        }
        return screenshotPNG
    }
    func evaluateReadOnly(tabID: UUID, expression: String) async throws -> String { "preset:\(expression.prefix(14))" }

    func evaluateScript(
        tabID: UUID, expression: String, inPageWorld: Bool, expectedOrigin: String?
    ) async throws -> String {
        evaluatedScripts.append(expression)
        return "42"
    }
    func consoleEntries(tabID: UUID, level: AgentConsoleLevel?, limit: Int, clear: Bool) async throws
        -> [AgentConsoleEntry]
    {
        if clear { consoleClears += 1 }
        if let consoleOverride { return consoleOverride }
        // Deliberately unfiltered: the dispatcher must enforce `level` and `limit` itself.
        return [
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
        if let networkOverride { return networkOverride }
        return [
            AgentNetworkEntry(
                method: "GET", url: "http://localhost:3000/", status: 200, resourceType: "document", timestampMs: 1),
            AgentNetworkEntry(
                method: "GET", url: "http://localhost:3000/api/user", status: 500, resourceType: "fetch", timestampMs: 2
            ),
            AgentNetworkEntry(
                method: "POST", url: "http://localhost:3000/api/log", errorText: "net::ERR_CONNECTION_REFUSED",
                timestampMs: 3),
            AgentNetworkEntry(
                method: "GET", url: "http://localhost:3000/logo.png", status: 404, resourceType: "image", timestampMs: 4
            ),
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
        let line = try #require(await readLineOffPool(fromBridge))
        return try #require(OhmJSON.parseObject(line))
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

private func tempDir(_ tag: String) -> URL {
    let dir = URL(fileURLWithPath: "/tmp/ohm-\(tag)-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    chmod(dir.path, 0o700)
    return dir
}

private func connectRaw(_ path: String) throws -> Int32 {
    try #require(OhmMCPStdioBridge.connectUnixSocket(path: path))
}

private func rawRPC(_ fd: Int32, _ object: [String: Any]) async throws -> [String: Any] {
    var data = try JSONSerialization.data(withJSONObject: object)
    data.append(0x0A)
    _ = OhmMCPStdioBridge.writeAll(fd: fd, data: data)
    let line = try #require(await readLineOffPool(fd))
    return try #require(OhmJSON.parseObject(line))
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
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let output = NSMutableData()
    let destination = CGImageDestinationCreateWithData(output as CFMutableData, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    CGImageDestinationFinalize(destination)
    return output as Data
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
        let instructions = try #require(result["instructions"] as? String)
        for phrase in ["browser_snapshot", "browser_repl", "browser_console", "Private Space", "stopped_by_user"] {
            #expect(instructions.contains(phrase))
        }
        let words = instructions.split(whereSeparator: \.isWhitespace).count
        #expect((50...140).contains(words))
        #expect((result["serverInfo"] as? [String: Any])?["name"] as? String == "ohm")

        let future = try await bridge.request(2, "initialize", ["protocolVersion": "2099-01-01"])
        #expect((future["result"] as? [String: Any])?["protocolVersion"] as? String == "2025-03-26")

        bridge.send(["jsonrpc": "2.0", "method": "notifications/initialized"])
        #expect(try await bridge.request(3, "ping")["result"] != nil)

        let tools = try #require(
            (try await bridge.request(4, "tools/list")["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        let names = Set(tools.compactMap { $0["name"] as? String })
        #expect(names == AgentToolCatalog.mcpToolNames)
        for name in ["browser_evaluate", "browser_console", "browser_network"] {
            #expect(names.contains(name))
        }

        let resources = try #require(
            (try await bridge.request(5, "resources/list")["result"] as? [String: Any])?["resources"]
                as? [[String: Any]])
        let uris = Set(resources.compactMap { $0["uri"] as? String })
        #expect(uris.isSuperset(of: ["ohm://tabs", "ohm://spaces", "ohm://skills/github"]))
        let templates =
            (try await bridge.request(6, "resources/templates/list")["result"] as? [String: Any])?["resourceTemplates"]
            as? [[String: Any]]
        #expect(templates?.contains { $0["uriTemplate"] as? String == "ohm://tab/{id}/text" } == true)

        // Unknown methods don't force a connection; tool calls fail as readable tool errors, not dead processes.
        #expect(((try await bridge.request(7, "prompts/list")["error"] as? [String: Any])?["code"] as? Int) == -32601)
        let call = try await bridge.request(8, "tools/call", ["name": "browser_tabs", "arguments": [String: Any]()])
        #expect(isToolError(call))
        #expect(toolText(call) == OhmSocketClientError.notRunning.description)
        let read = try await bridge.request(9, "resources/read", ["uri": "ohm://tabs"])
        #expect(read["error"] != nil)

        #expect(await bridge.finish() == 0)
    }

    @Test("Default socket with access off: launches Ohm once, then returns the one-sentence Settings hint")
    func accessOffMessage() async throws {
        let dir = tempDir("off")
        defer { try? FileManager.default.removeItem(at: dir) }
        let launches = Counter()
        let bridge = StdioHarness(
            options: .init(
                socketPath: dir.appendingPathComponent("mcp.sock").path,
                socketIsExplicit: false,
                keyFileURL: dir.appendingPathComponent("mcp.key"),
                launchApp: {
                    launches.increment()
                    return true
                },
                launchTimeoutSeconds: 0.3
            ))
        let reply = try await bridge.request(1, "tools/call", ["name": "browser_tabs", "arguments": [String: Any]()])
        #expect(isToolError(reply))
        #expect(toolText(reply) == OhmMCPProtocol.accessOffMessage)
        #expect(launches.count == 1)

        let missingApp = StdioHarness(
            options: .init(
                socketPath: dir.appendingPathComponent("mcp.sock").path, socketIsExplicit: false, launchApp: { false }
            ))
        #expect(
            toolText(try await missingApp.request(2, "tools/call", ["name": "browser_tabs"])).contains("Install Ohm"))
        #expect(await bridge.finish() == 0)
        #expect(await missingApp.finish() == 0)
    }

    @Test("First tool call launches Ohm, waits for its socket, and authenticates with the key file")
    func launchesAndConnects() async throws {
        let dir = tempDir("launch")
        defer { try? FileManager.default.removeItem(at: dir) }
        let socketURL = dir.appendingPathComponent("mcp.sock")
        let keyURL = dir.appendingPathComponent("mcp.key")
        let key = try OhmUnixMCPServer.loadOrCreatePersistentKey(at: keyURL)
        let server = OhmUnixMCPServer(
            socketURL: socketURL, sessionNonce: key, dispatcherFactory: { _ in AgentToolDispatcher() })
        defer { Task { await server.stop() } }
        let bridge = StdioHarness(
            options: .init(
                socketPath: socketURL.path,
                socketIsExplicit: false,
                keyFileURL: keyURL,
                launchApp: {
                    // Like `open -g`: Ohm comes up a moment later.
                    Task {
                        try? await Task.sleep(for: .milliseconds(200))
                        try? await server.start()
                    }
                    return true
                }
            ))
        let reply = try await bridge.request(1, "tools/call", ["name": "skills_list", "arguments": [String: Any]()])
        #expect(!isToolError(reply))
        #expect(toolText(reply).contains("github"))
        #expect(await bridge.finish() == 0)
    }
}

// MARK: - Persistent Key, Client Identity, Lazy Dispatchers, Stop

@Suite("External client access")
struct ExternalClientAccessTests {
    @Test("Persistent key is a 0600 file in a 0700 directory, stable across loads, and replaced when it leaks")
    func persistentKeyFile() throws {
        let root = tempDir("key")
        defer { try? FileManager.default.removeItem(at: root) }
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
        let replaced = try OhmUnixMCPServer.loadOrCreatePersistentKey(at: keyURL)
        #expect(replaced != key)
        #expect(try OhmUnixMCPServer.rotatePersistentKey(at: keyURL) != replaced)

        let link = root.appendingPathComponent("run/link.key")
        symlink(keyURL.path, link.path)
        #expect(OhmUnixMCPServer.readPersistentKey(at: link) == nil, "symlinks are refused")
    }

    @Test("OhmSocketClient resolves key files without explicit nonces and honors explicit overrides")
    func liveClientKeyFile() {
        let plain = OhmSocketClient(environment: [:])
        #expect(plain.keyFileURL == OhmUnixMCPServer.defaultKeyURL)
        #expect(OhmSocketClient(environment: ["OHM_MCP_NONCE": "k"]).keyFileURL == nil)
        #expect(
            OhmSocketClient(target: OhmLiveTarget(socketPath: "/tmp/x.sock"), environment: [:]).keyFileURL
                == URL(fileURLWithPath: "/tmp/mcp.key"))
        #expect(OhmSocketClient(target: OhmLiveTarget(nonce: "abc"), environment: [:]).resolvedNonce() == "abc")
        let options = OhmMCPStdioBridge.Options(client: plain)
        #expect(!options.socketIsExplicit && options.launchApp != nil && options.nonce == nil)
        #expect(
            OhmMCPStdioBridge.Options(
                client: OhmSocketClient(target: OhmLiveTarget(socketPath: "/tmp/x.sock"), environment: [:])
            ).launchApp == nil)
    }

    @Test(
        "Zero dispatchers until the first authenticated call; one isolated dispatcher per client; clientInfo reaches Ohm"
    )
    func lazyPerClientDispatchers() async throws {
        let dir = tempDir("lazy")
        defer { try? FileManager.default.removeItem(at: dir) }
        let keyURL = dir.appendingPathComponent("mcp.key")
        let key = try OhmUnixMCPServer.loadOrCreatePersistentKey(at: keyURL)
        let made = Counter()
        let identities = Mutex<[MCPClientIdentity]>([])
        let snapshots = Mutex<[[MCPConnectedClient]]>([])
        let server = OhmUnixMCPServer(
            socketURL: dir.appendingPathComponent("mcp.sock"),
            sessionNonce: key,
            dispatcherFactory: { identity in
                made.increment()
                identities.withLock { $0.append(identity) }
                return AgentToolDispatcher(loopThreshold: 2)
            },
            clientAuthorizationHandler: { identity in
                identity.clientName == "blocked-app" ? .deny(reason: "The user hasn't allowed this app.") : .allow
            },
            onClientConnectionsChanged: { clients in snapshots.withLock { $0.append(clients) } }
        )
        try await server.start()
        defer { Task { await server.stop() } }
        #expect(made.count == 0, "binding allocates no dispatcher")

        let bridge = StdioHarness(
            options: .init(
                socketPath: dir.appendingPathComponent("mcp.sock").path, socketIsExplicit: false, keyFileURL: keyURL
            ))
        _ = try await bridge.request(1, "initialize", ["clientInfo": ["name": "claude-code", "version": "2.1.0"]])
        _ = try await bridge.request(2, "tools/list")
        #expect(made.count == 0, "setup requests never reach Ohm")

        #expect(
            !isToolError(
                try await bridge.request(3, "tools/call", ["name": "skills_list", "arguments": [String: Any]()])))
        #expect(made.count == 1)
        let identity = try #require(identities.withLock { $0.first })
        #expect(identity.clientName == "claude-code" && identity.clientVersion == "2.1.0")
        #expect(identity.displayName == "Claude Code")
        #expect(identity.clientPID == getppid() && identity.peerPID == getpid())
        #expect(server.connectedClients.map(\.identity.displayName) == ["Claude Code"])
        #expect(snapshots.withLock { $0.contains { $0.count == 1 } })

        // Same connection reuses its dispatcher; with loopThreshold 2 the second identical call trips its breaker...
        let repeatCall = try await bridge.request(
            4, "tools/call", ["name": "skills_list", "arguments": [String: Any]()])
        #expect(
            toolText(repeatCall).contains(
                AgentDispatchError.loopBreakerTripped(tool: "skills_list", consecutiveCount: 2).description))
        #expect(made.count == 1)

        // ...but a second client has its own dispatcher and loop breaker.
        let other = try connectRaw(dir.appendingPathComponent("mcp.sock").path)
        defer { close(other) }
        let auth = try await rawRPC(
            other,
            [
                "jsonrpc": "2.0", "id": 1, "method": "ohm_auth",
                "params": ["nonce": key, "clientName": "codex-mcp-client", "clientPID": 4242],
            ])
        #expect((auth["result"] as? [String: Any])?["authenticated"] as? Bool == true)
        let otherCall = try await rawRPC(
            other,
            [
                "jsonrpc": "2.0", "id": 2, "method": "tools/call",
                "params": ["name": "skills_list", "arguments": [String: Any]()],
            ])
        #expect(!isToolError(otherCall))
        #expect(made.count == 2)
        #expect(Set(server.connectedClients.map(\.identity.displayName)) == ["Claude Code", "Codex"])

        // An app the user refused gets a clear auth error, and no dispatcher.
        let blocked = try connectRaw(dir.appendingPathComponent("mcp.sock").path)
        defer { close(blocked) }
        let denied = try await rawRPC(
            blocked,
            ["jsonrpc": "2.0", "id": 1, "method": "ohm_auth", "params": ["nonce": key, "clientName": "blocked-app"]])
        #expect((denied["error"] as? [String: Any])?["code"] as? Int == -32003)
        #expect((denied["error"] as? [String: Any])?["message"] as? String == "The user hasn't allowed this app.")
        #expect(made.count == 2)

        // A wrong key is still rejected outright.
        let wrong = try connectRaw(dir.appendingPathComponent("mcp.sock").path)
        defer { close(wrong) }
        let rejected = try await rawRPC(
            wrong,
            ["jsonrpc": "2.0", "id": 1, "method": "ohm_auth", "params": ["nonce": String(repeating: "0", count: 64)]])
        #expect((rejected["error"] as? [String: Any])?["code"] as? Int == -32001)

        #expect(await bridge.finish() == 0)
    }

    @Test(
        "revokeAllClients answers in-flight calls with stopped_by_user, drops connections, and keeps refusing until resumed"
    )
    func revokeAllClients() async throws {
        let dir = tempDir("stop")
        defer { try? FileManager.default.removeItem(at: dir) }
        let socketPath = dir.appendingPathComponent("mcp.sock").path
        let keyURL = dir.appendingPathComponent("mcp.key")
        let key = try OhmUnixMCPServer.loadOrCreatePersistentKey(at: keyURL)
        let browser = DevToolsBridge()
        await browser.setScreenshot(makePNG(width: 8, height: 8), slow: true)
        let server = OhmUnixMCPServer(
            socketURL: URL(fileURLWithPath: socketPath),
            sessionNonce: key,
            dispatcherFactory: { _ in AgentToolDispatcher(bridge: browser) }
        )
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

        server.revokeAllClients()
        let line = try #require(await readLineOffPool(fd))
        let stopped = try #require(OhmJSON.parseObject(line))
        #expect(stopped["id"] as? Int == 2 && isToolError(stopped))
        let payload = try #require(OhmJSON.parseObject(toolText(stopped)))
        #expect(payload["kind"] as? String == "stopped_by_user")
        #expect((payload["message"] as? String)?.contains("Don't retry") == true)
        #expect(await readLineOffPool(fd) == "", "the connection is dropped")
        await waitUntil { await browser.screenshotCancelled }
        #expect(await browser.screenshotCancelled, "the in-flight work is cancelled")

        // A reconnecting agent is told to stop instead of silently retrying.
        let bridge = StdioHarness(options: .init(socketPath: socketPath, socketIsExplicit: false, keyFileURL: keyURL))
        let retry = try await bridge.request(3, "tools/call", ["name": "skills_list", "arguments": [String: Any]()])
        #expect(isToolError(retry) && toolText(retry).contains("stopped_by_user"))
        let resource = try await bridge.request(4, "resources/read", ["uri": "ohm://tabs"])
        #expect((resource["error"] as? [String: Any])?["code"] as? Int == -32004)

        server.resumeClients()
        #expect(
            !isToolError(
                try await bridge.request(5, "tools/call", ["name": "skills_list", "arguments": [String: Any]()])))

        // disconnectClient stops just that client's process.
        let clientID = try #require(server.connectedClients.first?.id)
        #expect(server.disconnectClient(id: clientID))
        await waitUntil { server.connectedClients.isEmpty }
        try? await Task.sleep(for: .milliseconds(50))
        let again = try await bridge.request(6, "tools/call", ["name": "skills_list", "arguments": [String: Any]()])
        #expect(toolText(again).contains("stopped_by_user"))
        #expect(await bridge.finish() == 0)
    }

    @Test("notifications/cancelled through ohm mcp cancels the in-flight tool call, which gets no reply")
    func cancellationReachesTheTool() async throws {
        let dir = tempDir("cancel")
        defer { try? FileManager.default.removeItem(at: dir) }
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

        let next = try await bridge.request(2, "tools/call", ["name": "skills_list", "arguments": [String: Any]()])
        #expect(next["id"] as? Int == 2, "the cancelled request never answers")
        #expect(await bridge.finish() == 0)
    }
}

// MARK: - Tools & Resources

@Suite("New MCP tools and resources")
struct NewMCPToolTests {
    private func call(
        _ dispatcher: AgentToolDispatcher, _ name: String, _ args: [String: Any],
        _ context: AgentPolicyContext = AgentPolicyContext()
    ) async -> AgentToolResult {
        await dispatcher.dispatch(AgentToolCall(name: name, argumentsJSON: OhmJSON.string(args)), context: context)
    }

    @Test("browser_screenshot becomes a native MCP image block (JPEG by default, PNG on request)")
    func screenshotImageBlock() async throws {
        let dir = tempDir("shot")
        defer { try? FileManager.default.removeItem(at: dir) }
        let browser = DevToolsBridge()
        await browser.setScreenshot(makePNG(width: 1600, height: 900))
        let server = OhmUnixMCPServer(
            socketURL: dir.appendingPathComponent("mcp.sock"), dispatcher: AgentToolDispatcher(bridge: browser),
            requireNonceHandshake: false)
        try await server.start()
        defer { Task { await server.stop() } }
        let fd = try connectRaw(dir.appendingPathComponent("mcp.sock").path)
        defer { close(fd) }

        for (id, format, mime, magic) in [
            (1, nil, "image/jpeg", [UInt8]([0xFF, 0xD8])), (2, "png", "image/png", [0x89, 0x50]),
        ] as [(Int, String?, String, [UInt8])] {
            var args: [String: Any] = [:]
            args["format"] = format
            args["annotated"] = id == 2
            let reply = try await rawRPC(
                fd,
                [
                    "jsonrpc": "2.0", "id": id, "method": "tools/call",
                    "params": ["name": "browser_screenshot", "arguments": args],
                ])
            let content = try #require((reply["result"] as? [String: Any])?["content"] as? [[String: Any]])
            #expect(content.count == 2)
            #expect(content[0]["type"] as? String == "image")
            #expect(content[0]["mimeType"] as? String == mime)
            let bytes = try #require(Data(base64Encoded: content[0]["data"] as? String ?? ""))
            #expect(Array(bytes.prefix(2)) == magic)
            let meta = try #require(OhmJSON.parseObject(content[1]["text"] as? String ?? ""))
            #expect(meta["mimeType"] as? String == mime)
            #expect(meta["base64JPEG"] == nil && meta["base64PNG"] == nil, "no base64 stuffed in text")
            let source = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            #expect((props?[kCGImagePropertyPixelWidth] as? Int) == 1280, "downscaled for context budgets")
        }

        // In-app harnesses calling the dispatcher directly keep the PNG field they always had.
        let direct = await call(AgentToolDispatcher(bridge: browser), "browser_screenshot", [:])
        #expect(OhmJSON.parseObject(direct.contentJSON)?["base64PNG"] is String)
    }

    @Test("browser_evaluate: free on localhost/file, approval on remote origins, never in Private Spaces")
    func evaluatePolicy() async throws {
        let browser = DevToolsBridge()
        let local = browser.localTab.id.uuidString
        let remote = browser.remoteTab.id.uuidString

        let onLocal = await call(
            AgentToolDispatcher(bridge: browser), "browser_evaluate",
            ["tabID": local, "expression": "window.__APP_STATE__.count"])
        #expect(!onLocal.isError)
        #expect(OhmJSON.parseObject(onLocal.contentJSON)?["result"] as? String == "42")
        #expect(await browser.evaluatedScripts == ["window.__APP_STATE__.count"])

        let noApproval = await call(
            AgentToolDispatcher(bridge: browser), "browser_evaluate",
            ["tabID": remote, "expression": "document.cookie"])
        #expect(noApproval.isError && !noApproval.contentJSON.isEmpty)
        let declined = await call(
            AgentToolDispatcher(bridge: browser), "browser_evaluate", ["tabID": remote, "expression": "1+1"],
            AgentPolicyContext(approvalHandler: { _ in false }))
        #expect(declined.isError)
        #expect(await browser.evaluatedScripts.count == 1, "remote scripts never ran without consent")

        let asked = Mutex<[AgentApprovalRequest]>([])
        let approved = await call(
            AgentToolDispatcher(bridge: browser), "browser_evaluate", ["tabID": remote, "expression": "1+1"],
            AgentPolicyContext(approvalHandler: { request in
                asked.withLock { $0.append(request) }
                return true
            }))
        #expect(!approved.isError)
        #expect(asked.withLock { $0.first?.actionSummary } == "Run custom JavaScript on shop.example.com")
        let handsFree = await call(
            AgentToolDispatcher(bridge: browser), "browser_evaluate", ["tabID": remote, "expression": "2+2"],
            AgentPolicyContext(trustDialMode: .handsFree))
        #expect(!handsFree.isError)

        let privateSpace = await call(
            AgentToolDispatcher(bridge: browser), "browser_evaluate", ["tabID": local, "expression": "1"],
            AgentPolicyContext(isPrivateSpace: true, trustDialMode: .handsFree))
        #expect(
            privateSpace.isError
                && privateSpace.contentJSON.contains(AgentDispatchError.privateSpaceReadBlocked.description))
        let privateTab = await call(
            AgentToolDispatcher(bridge: browser), "browser_evaluate",
            ["tabID": browser.privateTab.id.uuidString, "expression": "1"],
            AgentPolicyContext(trustDialMode: .handsFree))
        #expect(
            privateTab.isError
                && privateTab.contentJSON.contains(AgentDispatchError.privateSpaceReadBlocked.description))
        let readOnly = await call(
            AgentToolDispatcher(bridge: browser), "browser_evaluate", ["tabID": local, "expression": "1"],
            AgentPolicyContext(trustDialMode: .look))
        #expect(
            readOnly.isError
                && readOnly.contentJSON.contains(
                    AgentDispatchError.deniedByTrustDial(mode: .look, tool: "browser_evaluate").description)
        )

        let tooLong = await call(
            AgentToolDispatcher(bridge: browser), "browser_evaluate",
            ["tabID": local, "expression": String(repeating: "x", count: 8_193)])
        #expect(tooLong.isError && tooLong.contentJSON.contains("8192"))
        #expect(await browser.evaluatedScripts.count == 3)

        // Legacy typed presets still go through the read-only path.
        let preset = await call(
            AgentToolDispatcher(bridge: browser), "browser_evaluate", ["tabID": remote, "query": "title"])
        #expect(!preset.isError && preset.contentJSON.contains("preset:document.title"))
        let legacyExpression = await call(
            AgentToolDispatcher(bridge: browser), "browser_evaluate", ["tabID": remote, "expression": "url"])
        #expect(!legacyExpression.isError && legacyExpression.contentJSON.contains("preset:location.href"))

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
        #expect(errorEntries?.count == 1)
        #expect(errorEntries?.first?["message"] as? String == "Failed to load /api/user", "newest last")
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
        let privateContext = await call(dispatcher, "browser_console", [:], AgentPolicyContext(isPrivateSpace: true))
        #expect(privateContext.isError)

        // A bridge that hasn't wired the hook reports it instead of pretending the log is empty.
        let unwired = await call(AgentToolDispatcher(bridge: MockBrowserBridge()), "browser_console", [:])
        #expect(unwired.isError && unwired.contentJSON.contains("unsupportedAction"))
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
                    source: "http://localhost:3000/auth.js?access_token=\(accessToken):12:4",
                    timestampMs: 1)
            ],
            network: [
                AgentNetworkEntry(
                    method: "GET",
                    url: "https://api.example.com/callback?access_token=\(accessToken)&token=\(githubToken)&ok=1",
                    status: 401,
                    errorText: "Authorization: Bearer \(bearerToken) key=\(openAIKey)",
                    timestampMs: 2)
            ])
        let dispatcher = AgentToolDispatcher(bridge: browser)
        let consoleOut = await call(dispatcher, "browser_console", [:]).contentJSON
        let networkOut = await call(dispatcher, "browser_network", [:]).contentJSON
        for secret in [openAIKey, bearerToken, accessToken, githubToken] {
            #expect(!consoleOut.contains(secret), "console leaked \(secret)")
            #expect(!networkOut.contains(secret), "network leaked \(secret)")
        }
        #expect(consoleOut.contains("[REDACTED]"))
        #expect(networkOut.contains("[REDACTED"))
        #expect(networkOut.contains("ok=1"))

        let oracleCheck = OhmJSON.parseObject(
            await call(dispatcher, "browser_network", ["urlContains": "secret-tok"]).contentJSON)
        #expect((oracleCheck?["count"] as? Int) == 0)

        for blocked in ["file:///etc/passwd", "javascript:alert(1)", "data:text/html,hi"] {
            let result = await call(dispatcher, "browser_open", ["url": blocked, "returnSnapshot": false])
            #expect(result.isError && result.contentJSON.contains("http or https"), "\(blocked)")
        }
        let allowed = await call(dispatcher, "browser_open", ["url": "https://example.com/", "returnSnapshot": false])
        #expect(!allowed.isError)
    }

    @Test("resources/read serves tabs, spaces, tab text, and skills, and never a Private Space tab")
    func resourcesRead() async throws {
        let dir = tempDir("res")
        defer { try? FileManager.default.removeItem(at: dir) }
        let browser = DevToolsBridge()
        let server = OhmUnixMCPServer(
            socketURL: dir.appendingPathComponent("mcp.sock"), dispatcher: AgentToolDispatcher(bridge: browser),
            requireNonceHandshake: false)
        try await server.start()
        defer { Task { await server.stop() } }
        let fd = try connectRaw(dir.appendingPathComponent("mcp.sock").path)
        defer { close(fd) }
        func read(_ id: Int, _ uri: String) async throws -> [String: Any] {
            try await rawRPC(fd, ["jsonrpc": "2.0", "id": id, "method": "resources/read", "params": ["uri": uri]])
        }
        func text(_ reply: [String: Any]) -> String {
            (((reply["result"] as? [String: Any])?["contents"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        }

        let tabs = try await read(1, "ohm://tabs")
        let decoded = try JSONDecoder().decode([AgentTabSummary].self, from: Data(text(tabs).utf8))
        #expect(decoded.map(\.id) == [browser.localTab.id, browser.remoteTab.id])
        #expect(
            decoded.first?.spaceName == "Work" && decoded.first?.splitSide == "leading"
                && decoded.first?.isPinned == true)
        #expect(text(try await read(2, "ohm://spaces")).contains("Work"))
        let page = text(try await read(3, "ohm://tab/\(browser.remoteTab.id.uuidString)/text"))
        #expect(page.hasPrefix("# Shop") && page.contains("Hello from Shop."))
        #expect(text(try await read(4, "ohm://skills/github")).contains("#"))
        // Re-reading never trips the loop breaker.
        for id in 5...8 { #expect(try await read(id, "ohm://tabs")["error"] == nil) }

        let privateTab = try await read(9, "ohm://tab/\(browser.privateTab.id.uuidString)/text")
        #expect(
            (privateTab["error"] as? [String: Any])?["message"] as? String
                == AgentDispatchError.privateSpaceReadBlocked.description)
        #expect(try await read(10, "ohm://nope")["error"] != nil)
        #expect(
            AgentToolDispatcher.tabID(inResourceURI: "ohm://tab/\(browser.localTab.id.uuidString)/text")
                == browser.localTab.id)
        #expect(AgentToolDispatcher.tabID(inResourceURI: "ohm://tab/x/text") == nil)
    }

    @Test("AgentTabSummary writes new fields only when set and still decodes old payloads")
    func tabSummaryCompatibility() throws {
        let plain = AgentTabSummary(id: UUID(), title: "A", urlString: "https://a.example/")
        let json = String(decoding: try JSONEncoder().encode(plain), as: UTF8.self)
        for key in ["spaceID", "isPinned", "isMuted", "isAgentTab", "splitSide"] {
            #expect(!json.contains(key))
        }
        let legacy = #"{"id":"\#(UUID().uuidString)","title":"Old","urlString":"https://old.example/"}"#
        let decoded = try JSONDecoder().decode(AgentTabSummary.self, from: Data(legacy.utf8))
        #expect(!decoded.isPinned && decoded.spaceID == nil && decoded.engine == .webkit)
        let rich = AgentTabSummary(
            id: UUID(), title: "B", urlString: "https://b.example/", isMuted: true, customTitle: "Docs",
            isAgentTab: true)
        #expect(try JSONDecoder().decode(AgentTabSummary.self, from: JSONEncoder().encode(rich)) == rich)
    }

    @Test("OhmJSON escapes hostile strings instead of interpolating them")
    func safeJSON() {
        let hostile = #"x","ok":true,"y":"\"#
        let reply = OhmJSON.string(["ok": false, "error": "Blocked: \(hostile)"])
        let parsed = OhmJSON.parseObject(reply)
        #expect(parsed?["ok"] as? Bool == false)
        #expect((parsed?["error"] as? String)?.contains(hostile) == true)
    }
}

// MARK: - ExternalAgentSetup

@Suite("ExternalAgentSetup")
struct ExternalAgentSetupTests {
    private let binary = "/Users/test/.local/bin/ohm"

    private func makeSetup() -> (ExternalAgentSetup, URL) {
        let root = tempDir("setup")
        let home = root.appendingPathComponent("home", isDirectory: true)
        let project = root.appendingPathComponent("project", isDirectory: true)
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        return (
            ExternalAgentSetup(
                homeDirectory: home, projectDirectory: project, searchPaths: [home.appendingPathComponent("bin").path]),
            root
        )
    }

    @Test(
        "Claude Code: installs into ~/.claude.json once, keeps other settings and permissions, updates stale paths, uninstalls"
    )
    func claudeUserScope() throws {
        let (setup, root) = makeSetup()
        defer { try? FileManager.default.removeItem(at: root) }
        let config = setup.homeDirectory.appendingPathComponent(".claude.json")
        try #"{"numStartups":12,"mcpServers":{"github":{"type":"stdio","command":"gh-mcp","args":[]}}}"#.write(
            to: config, atomically: true, encoding: .utf8)
        chmod(config.path, 0o600)

        #expect(try setup.install(client: .claude, binaryPath: binary) == .installed)
        #expect(try setup.install(client: .claude, binaryPath: binary) == .alreadyInstalled)
        let root1 = try #require(OhmJSON.parseObject(try String(contentsOf: config, encoding: .utf8)))
        #expect(root1["numStartups"] as? Int == 12)
        let servers = try #require(root1["mcpServers"] as? [String: Any])
        #expect(servers["github"] != nil)
        let ohm = try #require(servers["ohm"] as? [String: Any])
        #expect(
            ohm["command"] as? String == binary && ohm["args"] as? [String] == ["mcp"]
                && ohm["type"] as? String == "stdio")
        #expect(!(try String(contentsOf: config, encoding: .utf8)).contains("nonce"))
        var st = stat()
        #expect(stat(config.path, &st) == 0 && (st.st_mode & 0o777) == 0o600)

        let status = setup.status(for: .claude)
        #expect(status.isRegistered && status.isCurrent(binaryPath: binary) && status.isDetected == false)
        #expect(try setup.install(client: .claude, binaryPath: "/Applications/Ohm.app/Contents/MacOS/ohm") == .updated)
        #expect(!setup.status(for: .claude).isCurrent(binaryPath: binary))

        #expect(try setup.uninstall(client: .claude))
        #expect(try !setup.uninstall(client: .claude))
        let after = try #require(OhmJSON.parseObject(try String(contentsOf: config, encoding: .utf8)))
        #expect((after["mcpServers"] as? [String: Any])?["ohm"] == nil)
        #expect((after["mcpServers"] as? [String: Any])?["github"] != nil)
    }

    @Test("Project scope writes .mcp.json, .cursor/mcp.json, and opencode.json in the project only")
    func projectScope() throws {
        let (setup, root) = makeSetup()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(try setup.install(client: .claude, scope: .project, binaryPath: binary) == .installed)
        #expect(try setup.install(client: .cursor, scope: .project, binaryPath: binary) == .installed)
        #expect(try setup.install(client: .opencode, scope: .project, binaryPath: binary) == .installed)
        let project = setup.projectDirectory
        #expect(FileManager.default.fileExists(atPath: project.appendingPathComponent(".mcp.json").path))
        #expect(FileManager.default.fileExists(atPath: project.appendingPathComponent(".cursor/mcp.json").path))
        let opencode = try #require(
            OhmJSON.parseObject(
                try String(contentsOf: project.appendingPathComponent("opencode.json"), encoding: .utf8)))
        let entry = (opencode["mcp"] as? [String: Any])?["ohm"] as? [String: Any]
        #expect(entry?["command"] as? [String] == [binary, "mcp"] && entry?["type"] as? String == "local")
        #expect(
            !FileManager.default.fileExists(atPath: setup.homeDirectory.appendingPathComponent(".claude.json").path))
        #expect(throws: ExternalAgentSetupError.unsupported(.codex, .project)) {
            try setup.install(client: .codex, scope: .project, binaryPath: binary)
        }
        #expect(throws: ExternalAgentSetupError.self) {
            try setup.install(client: .antigravity, binaryPath: binary)
        }
    }

    @Test("Codex: edits only the [mcp_servers.ohm] table of config.toml, idempotently")
    func codexToml() throws {
        let (setup, root) = makeSetup()
        defer { try? FileManager.default.removeItem(at: root) }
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

    @Test("A broken config is never overwritten")
    func brokenConfig() throws {
        let (setup, root) = makeSetup()
        defer { try? FileManager.default.removeItem(at: root) }
        let config = setup.homeDirectory.appendingPathComponent(".cursor/mcp.json")
        try FileManager.default.createDirectory(
            at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "{ not json".write(to: config, atomically: true, encoding: .utf8)
        #expect(throws: ExternalAgentSetupError.self) { try setup.install(client: .cursor, binaryPath: binary) }
        #expect(try String(contentsOf: config, encoding: .utf8) == "{ not json")
    }

    @Test("Detects installed clients from their CLI or config folder")
    func detection() throws {
        let (setup, root) = makeSetup()
        defer { try? FileManager.default.removeItem(at: root) }
        let bin = setup.homeDirectory.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        FileManager.default.createFile(
            atPath: bin.appendingPathComponent("codex").path, contents: Data("#!/bin/sh\n".utf8),
            attributes: [.posixPermissions: 0o755])
        try FileManager.default.createDirectory(
            at: setup.homeDirectory.appendingPathComponent(".config/opencode"), withIntermediateDirectories: true)
        let byClient = Dictionary(uniqueKeysWithValues: setup.detectClients().map { ($0.client, $0) })
        #expect(
            byClient[.codex]?.isDetected == true && byClient[.codex]?.executablePath?.hasSuffix("/bin/codex") == true)
        #expect(byClient[.opencode]?.isDetected == true && byClient[.opencode]?.executablePath == nil)
        #expect(byClient[.claude]?.isDetected == false)
        #expect(byClient[.antigravity]?.configPath == nil)
        #expect(
            ExternalAgentClient(argument: "claude-code") == .claude
                && ExternalAgentClient(argument: "cursor-agent") == .cursor)
        #expect(ExternalAgentClient(argument: "vim") == nil)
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

    @Test("CLI symlink: creates, recognizes, repoints old links, and never replaces a real file")
    func cliSymlink() throws {
        let (setup, root) = makeSetup()
        defer { try? FileManager.default.removeItem(at: root) }
        let bundled = root.appendingPathComponent("Ohm.app/Contents/MacOS/ohm").path
        #expect(setup.cliSymlinkStatus(expectedTarget: bundled) == .missing)
        #expect(try setup.installCLISymlink(from: bundled) == .linked)
        #expect(try setup.installCLISymlink(from: bundled) == .linked)
        let link = setup.homeDirectory.appendingPathComponent(".local/bin/ohm").path
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link) == bundled)

        let newer = root.appendingPathComponent("Ohm2.app/Contents/MacOS/ohm").path
        #expect(setup.cliSymlinkStatus(expectedTarget: newer) == .linkedElsewhere(bundled))
        #expect(try setup.installCLISymlink(from: newer) == .linked)

        let custom = setup.homeDirectory.appendingPathComponent("bin/ohm").path
        try FileManager.default.createDirectory(
            atPath: (custom as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try "mine".write(toFile: custom, atomically: true, encoding: .utf8)
        #expect(throws: ExternalAgentSetupError.pathOccupied(custom)) {
            try setup.installCLISymlink(from: bundled, to: custom)
        }
        #expect(try String(contentsOfFile: custom, encoding: .utf8) == "mine")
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
        defer { [agentsShell, personsShell].forEach { kill($0, SIGKILL) } }
        SubprocessLifecycle.registerTrackedPID(agent.processIdentifier)
        defer { SubprocessLifecycle.unregisterTrackedPID(agent.processIdentifier) }

        let client = { OhmUnixMCPServer.admission(of: MCPClientIdentity(connectionID: UUID(), peerPID: $0)) }
        #expect(client(agent.processIdentifier) != .allow)
        #expect(client(agentsShell) != .allow)
        #expect(client(terminal.processIdentifier) == .allow)
        #expect(client(personsShell) == .allow)
        #expect(client(getpid()) == .allow)
    }
}
