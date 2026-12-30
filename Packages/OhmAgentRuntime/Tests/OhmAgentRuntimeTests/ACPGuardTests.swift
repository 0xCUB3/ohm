import Foundation
import OhmCore
import Testing

@testable import OhmAgentRuntime

/// What an ACP agent may do while file editing is off.
@Suite("ACP agents while file editing is off")
struct ACPGuardTests {
    /// An ACP agent that writes down how it was started and all it is told. It refuses every mode when told to.
    private struct Agent {
        let directory: URL
        var executable: String { directory.appendingPathComponent("agent").path }
        var log: [[String: Any]] {
            MockAgentScript.readJSONLines(at: directory.appendingPathComponent("log"))
        }
        func sent(_ method: String) -> [[String: Any]] {
            log.filter { $0["method"] as? String == method }.compactMap { $0["params"] as? [String: Any] }
        }

        init(refusesModes: Bool = false) throws {
            directory = try MockAgentScript.tempDirectory(prefix: "ohm-guard")
            try MockAgentScript.writePython(
                "agent", in: directory, imports: "json, os, sys",
                body: """
                    def note(value):
                        with open(os.path.dirname(os.path.abspath(__file__)) + "/log", "a") as log: log.write(json.dumps(value) + "\\n")
                    note({"args": sys.argv[1:], "env": {k: v for k, v in os.environ.items() if k.startswith(("OPENCODE_", "FX_"))}})
                    options = {"model": ["a", "b"], "effortLevel": ["low", "xhigh", "Deep-Think"]}
                    current = {"model": "a", "effortLevel": "low"}
                    def listed(): return {"configOptions": [{"id": k, "currentValue": current[k], "options": [{"value": v} for v in options[k]]} for k in options]}
                    for raw in sys.stdin:
                        request = json.loads(raw)
                        note(request)
                        method, params, reply = request["method"], request.get("params", {}), {"result": {}}
                        if method == "session/new": reply = {"result": {"sessionId": "s", **listed()}}
                        if method == "session/set_config_option": current[params["configId"]] = params["value"]; reply = {"result": listed()}
                        if method == "session/set_model": reply = {"error": {"code": -32601, "message": "gone"}}
                        if method == "session/set_mode" and \(refusesModes ? "True" : "False"): reply = {"error": {"code": -32602, "message": "mode not found"}}
                        if method == "session/prompt":
                            print(json.dumps({"jsonrpc": "2.0", "method": "session/update", "params": {"update": {"sessionUpdate": "agent_message_chunk", "content": {"text": json.dumps(current, sort_keys=True)}}}}), flush=True)
                        print(json.dumps({"jsonrpc": "2.0", "id": request["id"], **reply}), flush=True)
                    """)
        }

        func transport(_ id: String, arguments: [String]? = nil) -> any HarnessTransport {
            DiscoveredHarness(
                name: id, executablePath: executable, authStatus: .authenticated, providerID: id, baseKindID: id,
                customArguments: arguments, profileDirectoryPath: directory.appendingPathComponent("profile").path
            ).makeTransport()
        }
        func remove() { try? FileManager.default.removeItem(at: directory) }
    }

    private func run(_ transport: any HarnessTransport, _ requests: HarnessRequest...) async -> HarnessEvent? {
        var last: HarnessEvent?
        for request in requests {
            for await event in await transport.start(request: request) { last = event }
        }
        await transport.stop()
        return last
    }

    private let folder = FileManager.default.temporaryDirectory

    @Test("ACP uses the spelling the agent offered for a custom level")
    func customLevel() async throws {
        let agent = try Agent()
        defer { agent.remove() }
        let effort = try #require(HarnessReasoningEffort(rawValue: "deep-think"))
        let request = HarnessRequest(
            prompt: "go", model: "b", reasoningEffort: effort, workingDirectory: folder,
            policyContext: AgentPolicyContext(trustDialMode: .handsFree), permissionMode: .fullAccess)
        #expect(
            await run(agent.transport("custom"), request)
                == .completed(finalText: #"{"effortLevel": "Deep-Think", "model": "b"}"#))
    }

    @Test("An agent Ohm can't hold is refused before it starts, and runs in Full Access")
    func refusal() async throws {
        let look = AgentPolicyContext(trustDialMode: .look)
        let isPrivate = AgentPolicyContext(isPrivateSpace: true)
        let held = [
            HarnessRequest(prompt: "go", workingDirectory: folder),
            HarnessRequest(prompt: "go", permissionMode: .fullAccess),
            HarnessRequest(prompt: "go", workingDirectory: folder, policyContext: look, permissionMode: .fullAccess),
            HarnessRequest(
                prompt: "go", workingDirectory: folder, policyContext: isPrivate, permissionMode: .fullAccess),
        ]
        for id in ["cursor", "grok", "kiro", "fx", "gemini", "muse", "custom"] {
            let agent = try Agent()
            defer { agent.remove() }
            for request in held {
                await agent.transport(id).prewarm(request: request)
                guard case .failed(let message) = await run(agent.transport(id), request) else {
                    Issue.record("\(id) ran where Ohm can't hold it")
                    continue
                }
                #expect(message.contains("Ohm can't stop") && message.contains("changing files or running commands"))
            }
            #expect(agent.log.isEmpty)
            let full = HarnessRequest(
                prompt: "/go", model: "b", reasoningEffort: .max, workingDirectory: folder,
                policyContext: AgentPolicyContext(trustDialMode: .handsFree), permissionMode: .fullAccess)
            #expect(
                await run(agent.transport(id), full)
                    == .completed(finalText: #"{"effortLevel": "xhigh", "model": "b"}"#))
            let environment = agent.log.first?["env"] as? [String: String]
            #expect(environment?["FX_PERMISSION_MODE"] == (id == "fx" ? "full-access" : nil))
        }
    }

    @Test("OpenCode gets an agent of Ohm's with nothing but Ohm's tools, every turn, and no slash commands")
    func openCode() async throws {
        let agent = try Agent()
        defer { agent.remove() }
        let chat = UUID()
        func request(_ prompt: String, _ mode: HarnessPermissionMode = .guardMode) -> HarnessRequest {
            HarnessRequest(
                sessionID: chat, prompt: prompt, workingDirectory: folder,
                policyContext: AgentPolicyContext(trustDialMode: mode == .fullAccess ? .handsFree : .ask),
                permissionMode: mode, mcpSocketPath: "/x", persistSession: true)
        }
        _ = await run(agent.transport("opencode"), request("first"), request(" \n/boom"))
        let environment = try #require(agent.log.first?["env"] as? [String: String])
        let content = try #require(environment["OPENCODE_CONFIG_CONTENT"])
        let config = try #require(OhmJSON.parseObject(content))
        let name = try #require(config["default_agent"] as? String)
        let own = (config["agent"] as? [String: Any])?[name] as? [String: Any]
        let rules = try #require(own?["permission"] as? [String: String])
        // OpenCode goes by the last rule that matches, so the one for everything stands first.
        #expect(content.contains(#""permission":{"*":"deny","#))
        #expect(rules.filter { $0.value != "allow" } == ["*": "deny"])
        #expect(Set(rules.keys) == Set(AgentToolCatalog.askMCPTools.map { "ohm_\($0.name)" } + ["*"]))
        #expect(environment["OPENCODE_PURE"] == "1")
        #expect(agent.sent("session/set_mode").map { $0["modeId"] as? String } == [name, name])
        let prompts = agent.sent("session/prompt").compactMap {
            (($0["prompt"] as? [[String: Any]])?.first?["text"] as? String)?.trimmingCharacters(
                in: .whitespacesAndNewlines)
        }
        #expect(prompts.count == 2 && prompts.allSatisfy { !$0.hasPrefix("/") })

        let full = try Agent()
        defer { full.remove() }
        _ = await run(full.transport("opencode"), request("go", .fullAccess))
        #expect((full.log.first?["env"] as? [String: String])?["OPENCODE_CONFIG_CONTENT"] == nil)
        #expect(full.sent("session/set_mode").isEmpty)
    }

    @Test("Antigravity asks before it acts whatever it was set to, and one that won't doesn't run")
    func antigravity() async throws {
        let arguments = ["acp", "--dangerously-skip-permissions"]
        let request = HarnessRequest(prompt: "go", workingDirectory: folder)
        for refuses in [false, true] {
            let agent = try Agent(refusesModes: refuses)
            defer { agent.remove() }
            let last = await run(agent.transport("antigravity", arguments: arguments), request)
            #expect((agent.log.first?["args"] as? [String])?.contains("--dangerously-skip-permissions") == false)
            #expect(agent.sent("session/set_mode").map { $0["modeId"] as? String } == ["default"])
            #expect(agent.sent("session/prompt").isEmpty == refuses)
            if refuses, case .failed(let message) = last { #expect(message.contains("Ohm can't stop")) }
        }
        let data = try #require(AntigravityProfileSupport.settingsJSONData(authMethod: "oauth-personal"))
        let settings = try #require(OhmJSON.parseObject(String(decoding: data, as: UTF8.self)))
        let asked = (settings["permissions"] as? [String: [String]])?["ask"] ?? []
        #expect(Set(asked).isSuperset(of: ["command(*)", "write_file(*)"]))
        #expect(settings["toolPermission"] as? String == "request-review")
    }
}
