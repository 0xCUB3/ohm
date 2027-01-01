import Foundation
import OhmCore
import Testing

@testable import OhmAgentRuntime

/// A `pi` (python) that speaks its RPC mode and writes down how it was started and what it was told.
private struct FakePi {
    let directory: URL
    let executable: URL

    /// `history` is how many messages the session it opens already has.
    init(history: Int = 0) throws {
        directory = try MockAgentScript.tempDirectory(prefix: "ohm-pi-test")
        executable = try MockAgentScript.writePython(
            "pi", in: directory, imports: "json, os, sys",
            body: """
                here = os.path.dirname(os.path.abspath(__file__))
                def note(value):
                    with open(here + "/log", "a") as log: log.write(json.dumps(value) + "\\n")
                def say(**record): print(json.dumps(record), flush=True)
                if "--version" in sys.argv:
                    print("1.11.0"); sys.exit()
                args = sys.argv[1:]
                note({"args": args, "access": os.environ.get("OHM_PI_ACCESS"), "mcp": os.environ.get("OHM_PI_MCP"),
                      "nonce": os.environ.get("OHM_MCP_NONCE"), "cwd": os.path.realpath(os.getcwd()),
                      "extension": open(args[args.index("--extension") + 1]).read() if "--extension" in args else None})
                first = {"id": "small", "provider": "lab", "name": "Small", "reasoning": True, "thinkingLevelMap": {"minimal": None, "max": "max", "zeta": "deep", "extra": "more", "hidden": None}}
                second = {"id": "org/big", "provider": "lab", "name": "Big", "reasoning": False, "thinkingLevelMap": {"ultra": "deep"}}
                sparse = {"id": "sparse", "provider": "lab", "reasoning": True, "thinkingLevelMap": {"high": None}}
                disabled = {"id": "disabled", "provider": "lab", "reasoning": True,
                            "thinkingLevelMap": {"off": None, "minimal": None, "low": None, "medium": None, "high": None}}
                session = args[args.index("--session-id") + 1] if "--session-id" in args else "none"
                def answer(text, reason="stop"):
                    say(type="message_start", message={"role": "assistant", "content": []})
                    say(type="message_update", assistantMessageEvent={"type": "text_delta", "delta": text})
                    say(type="message_end", message={"role": "assistant", "content": [{"type": "text", "text": text}],
                        "stopReason": reason, "usage": {"input": 5, "output": 2, "cost": {"total": 0.001}}})
                for raw in sys.stdin:
                    command = json.loads(raw)
                    note(command)
                    kind, data = command["type"], None
                    if kind == "extension_ui_response": continue
                    if kind == "get_state":
                        data = {"model": first, "thinkingLevel": "high", "sessionId": session, "messageCount": \(history)}
                    if kind == "get_available_models": data = {"models": [second, first, sparse, disabled]}
                    if kind == "set_model":
                        data = next((m for m in [first, second] if [m["provider"], m["id"]] == [command["provider"], command["modelId"]]), None)
                        if data is None:
                            say(type="response", id=command["id"], command=kind, success=False, error="Model not found: x")
                            continue
                    if kind == "prompt": data = {"disposition": "started"}
                    say(type="response", id=command.get("id"), command=kind, success=True, data=data)
                    if kind == "prompt":
                        say(type="agent_start")
                        if "wait" in command["message"]: continue
                        say(type="extension_ui_request", id="ask", method="confirm", title="Sure?")
                        say(type="message_update", assistantMessageEvent={"type": "thinking_delta", "delta": "Hm"})
                        answer("Looking", "toolUse")
                        say(type="tool_execution_start", toolCallId="c1", toolName="mcp__ohm_ask__browser_open", args={"url": "https://a.example/?q=1"})
                        say(type="tool_execution_end", toolCallId="c1", toolName="mcp__ohm_ask__browser_open", result={"content": [{"type": "text", "text": "No"}]}, isError=True)
                        answer("Done")
                        say(type="agent_settled", aborted=False)
                    if kind == "abort":
                        say(type="message_end", message={"role": "assistant", "content": [], "stopReason": "aborted"})
                        say(type="agent_settled", aborted=True)
                """)
    }

    var log: [[String: Any]] {
        MockAgentScript.readJSONLines(at: directory.appendingPathComponent("log"))
    }
    var arguments: [String] { log.first?["args"] as? [String] ?? [] }
    var prompts: [String] { log.compactMap { $0["type"] as? String == "prompt" ? $0["message"] as? String : nil } }

    func harness() -> PiHarness {
        PiHarness(executablePath: executable.path, ohmBinaryPath: "/x/ohm", idleTimeoutSeconds: 10)
    }
    func remove() { try? FileManager.default.removeItem(at: directory) }
}

@Suite("Pi over its RPC mode")
struct PiHarnessTests {
    private func events(_ harness: PiHarness, _ request: HarnessRequest) async -> [HarnessEvent] {
        var events: [HarnessEvent] = []
        for await event in await harness.start(request: request) { events.append(event) }
        return events
    }

    @Test("A turn streams its thinking, tool call and answer, and the next one goes on in the same process")
    func turnWithToolCall() async throws {
        let pi = try FakePi()
        defer { pi.remove() }
        let harness = pi.harness()
        let chat = UUID()
        func request(_ prompt: String, model: String?) -> HarnessRequest {
            HarnessRequest(
                sessionID: chat, prompt: prompt, model: model, reasoningEffort: .max, mcpSocketPath: "/x/ohm.sock",
                mcpNonce: "secret-nonce", persistSession: true)
        }
        await harness.prewarm(request: request("", model: nil))
        let first = await events(harness, request("/open", model: "lab/org/big"))
        #expect(
            first == [
                .modelResolved("Big"), .reasoningDelta("Hm"), .textDelta("Looking"),
                .usage(HarnessUsage(inputTokens: 5, outputTokens: 2, costMicros: 1000)),
                .toolCallStarted(name: "browser_open", callID: "c1"),
                .toolCallDetail(callID: "c1", kind: .browser, target: "https://a.example/", count: nil),
                .toolCallWork(callID: "c1", AgentStepWork(page: .init(address: "https://a.example/"))),
                .toolCallFinished(name: "browser_open", callID: "c1", isError: true, failure: "No"),
                .textDelta("Done"), .usage(HarnessUsage(inputTokens: 10, outputTokens: 4, costMicros: 2000)),
                .completed(finalText: "Done"),
            ])
        #expect(await events(harness, request("again", model: "default")).first == .modelResolved("Small"))
        #expect(
            await events(harness, request("never sent", model: "lab/gone")) == [.failed(message: "Model not found: x")])
        #expect(await harness.spawnCount == 1)
        #expect(await harness.lastSessionID == chat.uuidString)
        await harness.stop()

        // Guard reads no slash command, a dialog nobody can see is dismissed, and the nonce stays in the environment.
        #expect(pi.prompts == ["\n/open", "again"])
        #expect(pi.log.contains { $0["id"] as? String == "ask" && $0["cancelled"] as? Bool == true })
        let start = try #require(pi.log.first)
        #expect(start["nonce"] as? String == "secret-nonce")
        for key in ["mcp", "extension"] { #expect((start[key] as? String)?.contains("secret-nonce") == false) }
        #expect(!pi.arguments.joined(separator: " ").contains("secret-nonce"))
    }

    @Test("Stopping a turn asks Pi to abort and keeps the process")
    func abort() async throws {
        let pi = try FakePi()
        defer { pi.remove() }
        let harness = pi.harness()
        let stream = await harness.start(request: HarnessRequest(prompt: "wait", persistSession: true))
        let turn = Task { () -> [HarnessEvent] in
            var events: [HarnessEvent] = []
            for await event in stream { events.append(event) }
            return events
        }
        while pi.prompts.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await harness.interrupt())
        #expect(await turn.value.last == .failed(message: "Pi stopped before producing an answer."))
        #expect(await harness.hasWarmSession)
        await harness.stop()
    }

    @Test("Pi gets its own tools only in a folder, and in Read only just those that read")
    func permissionModes() async throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        let look = AgentPolicyContext(trustDialMode: .look)
        let cases: [(request: HarnessRequest, tools: [String])] = [
            (
                HarnessRequest(prompt: "a", workingDirectory: folder, mcpSocketPath: "/x"),
                ["--tools", "mcp__ohm_ask__*"]
            ),
            (HarnessRequest(prompt: "a", workingDirectory: folder), ["--no-tools"]),
            (
                HarnessRequest(prompt: "a", permissionMode: .fullAccess, mcpSocketPath: "/x"),
                ["--tools", "mcp__ohm_ask__*"]
            ),
            (
                HarnessRequest(
                    prompt: "a", workingDirectory: folder, policyContext: look, permissionMode: .fullAccess,
                    mcpSocketPath: "/x"), ["--tools", "read,grep,find,ls,mcp__ohm_ask__*"]
            ),
            (
                HarnessRequest(
                    prompt: "a", workingDirectory: folder,
                    policyContext: AgentPolicyContext(trustDialMode: .handsFree), permissionMode: .fullAccess,
                    mcpSocketPath: "/x"),
                []
            ),
        ]
        for (request, tools) in cases {
            let pi = try FakePi()
            defer { pi.remove() }
            _ = await events(pi.harness(), request)
            let isFull = tools.isEmpty
            #expect(pi.log.first?["access"] as? String == request.effectivePermissionMode.rawValue)
            #expect(!pi.arguments.contains("--approve"))
            #expect(pi.arguments.contains("--no-approve") == !isFull)
            #expect(pi.arguments.contains("--no-session") && !pi.arguments.contains("--no-extensions"))
            if let flag = tools.first {
                let index = try #require(pi.arguments.firstIndex(of: flag))
                #expect(Array(pi.arguments[index...].prefix(tools.count)) == tools)
            } else {
                #expect(!pi.arguments.contains("--tools") && !pi.arguments.contains("--no-tools"))
            }
        }
    }

    @Test("In a Private Space Pi runs without its extensions, and says so when the model came from one")
    func privateSpace() async throws {
        for (model, sent) in [("lab/small", ["go"]), ("extension/model", [])] {
            let pi = try FakePi()
            defer { pi.remove() }
            let request = HarnessRequest(
                prompt: "go", model: model, policyContext: AgentPolicyContext(isPrivateSpace: true), mcpSocketPath: "/x"
            )
            let last = await events(pi.harness(), request).last
            #expect(pi.prompts == sent)
            #expect(pi.arguments.contains("--no-extensions") && pi.arguments.contains("builtin:mcp"))
            #expect(pi.arguments.contains("--no-session"))
            if sent.isEmpty, case .failed(let message) = last { #expect(message.contains("comes from a Pi extension")) }
        }
    }

    @Test("A saved chat Pi no longer has starts over with the handoff, and one it has doesn't")
    func resume() async throws {
        for (history, sent) in [(0, "handoff"), (4, "next")] {
            let pi = try FakePi(history: history)
            defer { pi.remove() }
            let harness = pi.harness()
            let request = HarnessRequest(
                prompt: "next", resumeFallbackPrompt: "handoff", resumeSessionID: "saved-1", persistSession: true)
            await harness.prewarm(request: request)
            _ = await events(harness, request)
            await harness.stop()
            #expect(pi.prompts == [sent])
            #expect(pi.arguments.contains("saved-1"))
        }
    }

    @Test("Discovery finds pi with its version, sign-in and own models, the default first")
    func discovery() throws {
        let pi = try FakePi()
        defer { pi.remove() }
        let report = HarnessDiscovery.scan(
            homeDirectory: pi.directory, pathEntriesOverride: [pi.directory.path, "/usr/bin", "/bin"])
        let found = try #require(report.harnesses.first { $0.providerID == "pi" })
        #expect(found.version == "v1.11.0" && found.authStatus == .authenticated && found.authDetail == "lab")
        #expect(found.listedModels.map(\.id) == ["lab/small", "lab/org/big", "lab/sparse", "lab/disabled"])
        let models = HarnessModelCatalog().models(for: .pi, listed: found.listedModels)
        #expect(models.first?.efforts.map(\.rawValue) == ["off", "low", "medium", "high", "max", "extra", "zeta"])
        #expect(models.dropFirst().map(\.efforts) == [[.off], [.off, .minimal, .low, .medium], [.off]])
        #expect(models.map(\.defaultEffort) == [.high, .off, .medium, .off])
        #expect(found.makeTransport() is PiHarness)
    }

    @Test("An agent that is there but can't run says why, and is never called missing")
    func foundButCannotRun() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-broken-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        for name in ["pi", "opencode"] {
            let file = directory.appendingPathComponent(name)
            try "#!/usr/bin/env ohm-no-such-node\n".write(to: file, atomically: true, encoding: .utf8)
            chmod(file.path, 0o755)
        }
        let settings = LocalProviderSettingsService(
            storageURL: directory.appendingPathComponent("providers.json"),
            scanOverride: { _, _ in
                HarnessDiscovery.scan(
                    homeDirectory: directory, pathEntriesOverride: [directory.path, "/usr/bin", "/bin"])
            })
        let providers = settings.snapshot().providers
        #expect(providers.map(\.id) == ["pi", "opencode"])
        for provider in providers {
            #expect(provider.compactStatusLine == "Installed, but it can't run · ohm-no-such-node is missing")
            #expect(provider.isInstalled && !provider.isReadyToRun)
        }
        let harness = PiHarness(executablePath: directory.appendingPathComponent("pi").path)
        #expect(
            await events(harness, HarnessRequest(prompt: "a"))
                == [.failed(message: "Pi stopped before it answered: ohm-no-such-node is missing")])
    }
}
