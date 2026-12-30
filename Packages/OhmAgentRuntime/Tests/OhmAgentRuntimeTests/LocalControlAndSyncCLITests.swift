import Foundation
import OhmAgentRuntime
import OhmCore
import OhmPageProbe
import Testing

@Suite("Local Control Socket & Sync CLI Routing")
struct LocalControlAndSyncCLITests {
    @Test("Dev tools route through both help forms and preserve command flags")
    func routesDevTools() {
        for command in ["console", "network", "inspect"] {
            #expect(OhmCLIArgParser.knownSubcommands.contains(command))
            #expect(OhmCLIArgParser.routeTopLevel(["help", command]) == .help(command))
            #expect(OhmCLIArgParser.routeTopLevel([command, "--help"]) == .help(command))
            #expect(OhmCLIArgParser.routeTopLevel([command, "--json"]) == .subcommand(command, ["--json"]))
        }
    }

    @Test("OhmCLIArgParser routes sync subcommand and --help cleanly")
    func routesSyncSubcommand() {
        #expect(
            OhmCLIArgParser.routeTopLevel(["sync", "status", "--json"])
                == .subcommand("sync", ["status", "--json"])
        )
        #expect(OhmCLIArgParser.routeTopLevel(["sync", "--help"]) == .help("sync"))
        #expect(
            OhmCLIArgParser.routeTopLevel(["sync", "pair", "ohm://pair?d=abc"])
                == .subcommand("sync", ["pair", "ohm://pair?d=abc"])
        )
    }

    @Test("OhmCLIArgParser extracts --device <name-or-id> from anywhere and flags missing values")
    func extractsDeviceLiveTarget() {
        let (before, restBefore) = OhmCLIArgParser.extractLiveTarget(["--device", "m4mbp", "tabs", "--json"])
        #expect(before == OhmLiveTarget(device: "m4mbp"))
        #expect(!before.isSpecified)
        #expect(restBefore == ["tabs", "--json"])

        let deviceID = UUID().uuidString
        let (after, restAfter) = OhmCLIArgParser.extractLiveTarget([
            "snapshot", "--tab", "1234", "--device", deviceID,
        ])
        #expect(after == OhmLiveTarget(device: deviceID))
        #expect(restAfter == ["snapshot", "--tab", "1234"])

        let (dangling, danglingRest) = OhmCLIArgParser.extractLiveTarget(["--device", "--json", "tabs"])
        #expect(dangling == OhmLiveTarget())
        #expect(OhmCLIArgParser.routeTopLevel(danglingRest) == .missingValue("--device"))
        #expect(
            OhmCLIArgParser.routeTopLevel(OhmCLIArgParser.extractLiveTarget(["tabs", "--device"]).rest)
                == .missingValue("--device"))
    }

    @Test("The control socket admits 16 simultaneous clients and closes the next connection")
    func controlServerBoundsConcurrentClients() async throws {
        let directory = URL(fileURLWithPath: "/tmp/ohm-ctl-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let socket = directory.appendingPathComponent("control.sock")
        let (hold, release) = AsyncStream<Void>.makeStream()
        let gate = Task { for await _ in hold {} }
        let server = LocalUnixJSONControlServer(socketURL: socket) { action, _ in
            if action == "hold" { await gate.value }
            return #"{"ok":true}"#
        }
        try server.start()
        defer { server.stop() }
        var clients: [Int32] = []
        defer {
            release.finish()
            for fd in clients { close(fd) }
        }
        for _ in 1...16 {
            let fd = try #require(OhmMCPStdioBridge.connectUnixSocket(path: socket.path))
            clients.append(fd)
            try #require(OhmMCPStdioBridge.writeAll(fd: fd, data: Data("{\"action\":\"hold\"}\n".utf8)))
        }
        // The server may close the overflow client before the peer check in connectUnixSocket returns.
        if let overflow = OhmMCPStdioBridge.connectUnixSocket(path: socket.path) {
            defer { close(overflow) }
            _ = OhmMCPStdioBridge.writeAll(fd: overflow, data: Data("{\"action\":\"status\"}\n".utf8))
            let reply = await readLineOffPool(overflow)
            #expect(reply == nil || reply == "")
        }
        release.finish()
        for fd in clients {
            #expect(await readLineOffPool(fd) == #"{"ok":true}"#)
        }
    }

    @Test("LocalUnixJSONControlServer enforces requiredNonce and serves OhmServiceManager.callAppControl")
    func controlServerEnforcesNonceAndRoundTrips() throws {
        let tempHome = URL(fileURLWithPath: "/tmp/ohm-ctl-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let service = OhmServiceManager(homeDirectory: tempHome)
        let secret = "test-session-nonce-0123456789abcdef"
        let server = LocalUnixJSONControlServer(
            socketURL: service.appControlSocketURL,
            requiredNonce: secret
        ) { action, rawJSON in
            let params = OhmJSON.parseObject(rawJSON) ?? [:]
            return OhmJSON.string([
                "ok": true,
                "echoAction": action,
                "enabled": (params["enabled"] as? Bool) ?? false,
            ])
        }
        try server.start()
        defer { server.stop() }

        // Missing or wrong nonce must be denied.
        let denied = try service.callAppControl(["action": "host", "enabled": true], nonce: "wrong", timeoutSeconds: 5)
        #expect(denied["ok"] as? Bool == false)

        // Matching nonce succeeds.
        let reply = try service.callAppControl(["action": "host", "enabled": true], nonce: secret, timeoutSeconds: 5)
        #expect(reply["ok"] as? Bool == true)
        #expect(reply["echoAction"] as? String == "host")
        #expect(reply["enabled"] as? Bool == true)

        // Auto-discovers `run/mcp.key` alongside `ohm-app.sock` when no explicit nonce is passed.
        let keyURL = service.appControlSocketURL.deletingLastPathComponent().appendingPathComponent("mcp.key")
        try Data((secret + "\n").utf8).write(to: keyURL, options: .atomic)
        let autoReply = try service.callAppControl(["action": "status"], timeoutSeconds: 5)
        #expect(autoReply["ok"] as? Bool == true)
        #expect(autoReply["echoAction"] as? String == "status")

        let fallbackReply = try service.callAppOrDaemonControl(
            ["action": "status"],
            timeoutSeconds: 5
        )
        #expect(fallbackReply["ok"] as? Bool == true)
        #expect(fallbackReply["echoAction"] as? String == "status")
    }

    @Test("ohm CLI rejects missing/malformed flags before RPC while preserving negative coordinates and free-form text")
    func cliRejectsMalformedFlagsAndPreservesValidValues() async throws {
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let ohmBinary = packageRoot.appendingPathComponent(".build/debug/ohm")
        guard FileManager.default.isExecutableFile(atPath: ohmBinary.path) else {
            Issue.record("Expected built ohm CLI at \(ohmBinary.path)")
            return
        }

        let bridge = CLIFlagTestBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let repl = OhmJSREPL(dispatcher: dispatcher)
        await dispatcher.setREPLEvaluator { code, policy, timeoutSeconds in
            try await repl.evaluate(code, context: policy, timeoutSeconds: timeoutSeconds).reply
        }
        let nonce = OhmUnixMCPServer.generate256BitNonce()
        let socketDir = URL(fileURLWithPath: "/tmp/ohm-f-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(
            at: socketDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let socketURL = socketDir.appendingPathComponent("s.sock")
        let server = OhmUnixMCPServer(
            socketURL: socketURL,
            dispatcher: dispatcher,
            sessionNonce: nonce,
            policyContextProvider: {
                AgentPolicyContext(
                    trustDialMode: .ask, approvalHandler: { _ in true },
                    permissions: { AgentPermissions(mode: .handsFree) })
            })
        try await server.start()
        defer { try? FileManager.default.removeItem(at: socketDir) }

        func runCLI(_ args: [String]) async throws -> (status: Int32, stdout: String, stderr: String) {
            try await withCheckedThrowingContinuation { continuation in
                let process = Process()
                let out = Pipe()
                let err = Pipe()
                process.executableURL = ohmBinary
                process.arguments = ["--socket", socketURL.path, "--nonce", nonce] + args
                process.standardOutput = out
                process.standardError = err
                process.terminationHandler = { finished in
                    let stdout = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    let stderr = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    continuation.resume(returning: (finished.terminationStatus, stdout, stderr))
                }
                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }

        let missingFlagValue = try await runCLI(["console", "--limit", "--json"])
        #expect(missingFlagValue.status == 2, "\(missingFlagValue.stderr)\(missingFlagValue.stdout)")
        #expect(missingFlagValue.stderr.contains("--limit"))

        let trailingMissing = try await runCLI(["console", "--limit"])
        #expect(trailingMissing.status == 2, "\(trailingMissing.stderr)\(trailingMissing.stdout)")

        let invalidNetworkStatus = try await runCLI(["network", "--status", "invalid"])
        #expect(invalidNetworkStatus.status == 2, "\(invalidNetworkStatus.stderr)\(invalidNetworkStatus.stdout)")
        #expect(invalidNetworkStatus.stderr.contains("--status"))

        let invalidThreadListLimit = try await runCLI(["thread", "list", "--limit", "abc"])
        #expect(invalidThreadListLimit.status == 2, "\(invalidThreadListLimit.stderr)\(invalidThreadListLimit.stdout)")
        #expect(invalidThreadListLimit.stderr.contains("--limit"))

        let invalidThreadMaxTurns = try await runCLI(["thread", "read", "thread-1", "--max-turns", "1.5"])
        #expect(invalidThreadMaxTurns.status == 2, "\(invalidThreadMaxTurns.stderr)\(invalidThreadMaxTurns.stdout)")
        #expect(invalidThreadMaxTurns.stderr.contains("--max-turns"))

        // None of the malformed invocations above should have reached the bridge.
        #expect(await bridge.callCount == 0)

        let negativeCoords = try await runCLI(["inspect", "--x", "-10", "--y", "-20", "--json"])
        #expect(negativeCoords.status == 0, "\(negativeCoords.stderr)\(negativeCoords.stdout)")
        let recordedPoint = await bridge.lastInspectPoint
        #expect(recordedPoint?.x == -10 && recordedPoint?.y == -20)

        let freeForm = try await runCLI(["act", "--name", "Save -10", "click"])
        #expect(freeForm.status == 0, "\(freeForm.stderr)\(freeForm.stdout)")
        #expect(await bridge.resolvedNames.last == "Save -10")

        let dashPrefixedText = try await runCLI(["act", "--name", "--not-a-flag", "click"])
        #expect(dashPrefixedText.status == 0, "\(dashPrefixedText.stderr)\(dashPrefixedText.stdout)")
        #expect(await bridge.resolvedNames.last == "--not-a-flag")
    }
}

private actor CLIFlagTestBridge: StubOhmBrowserBridge {
    let tabID = UUID()
    private(set) var callCount = 0
    private(set) var lastInspectPoint: (x: Double?, y: Double?)?
    private(set) var resolvedNames: [String] = []
    private let ref = PageRef.test(
        index: 1, role: "button", name: "Save -10", tag: "button", origin: "https://demo.test", isSubmitLike: true)

    func listTabs(includePrivate: Bool) async -> [AgentTabSummary] {
        [AgentTabSummary(id: tabID, title: "Demo", urlString: "https://demo.test/", isActive: true)]
    }
    func activeTabID() async -> UUID? { tabID }
    func consoleEntries(tabID: UUID, level: AgentConsoleLevel?, limit: Int, clear: Bool) async throws
        -> [AgentConsoleEntry]
    {
        callCount += 1
        return []
    }
    func networkEntries(tabID: UUID, statusMin: Int?, urlContains: String?, limit: Int, clear: Bool) async throws
        -> [AgentNetworkEntry]
    {
        callCount += 1
        return []
    }
    func inspectElement(tabID: UUID, ref: String?, selector: String?, x: Double?, y: Double?) async throws
        -> PageDevToolsInspection
    {
        callCount += 1
        lastInspectPoint = (x, y)
        return PageDevToolsInspection(found: false, error: "ok")
    }
    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?, rootRef: String?)
        async throws -> AgentSnapshotResult
    {
        AgentSnapshotResult(
            tree: "[e1] button \"Save -10\"", diff: "", generation: 1, url: "https://demo.test/", title: "Demo",
            refsCount: 1, refs: [ref])
    }
    func resolveRef(_ query: AgentElementQuery, in tabID: UUID) async throws -> PageRef {
        callCount += 1
        if let name = query.name { resolvedNames.append(name) }
        return ref
    }
    func act(
        tabID: UUID, ref: String, action: String, text: String?, clearFirst: Bool, expectedGeneration: Int?,
        place: AgentActPlace
    ) async throws -> AgentActResult {
        callCount += 1
        return AgentActResult(ok: true, ref: ref, action: action)
    }
}
