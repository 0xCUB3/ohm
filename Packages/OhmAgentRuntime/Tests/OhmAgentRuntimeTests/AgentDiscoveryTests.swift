import Foundation
import OhmCore
import Testing

@testable import OhmAgentRuntime

/// Agents this Mac may not have, played by small scripts.
@Suite("Agent discovery")
struct AgentDiscoveryTests {
    private func folder(_ scripts: [String: String]) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-agents-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (name, body) in scripts {
            let file = directory.appendingPathComponent(name)
            try "#!/bin/sh\n\(body)\n".write(to: file, atomically: true, encoding: .utf8)
            chmod(file.path, 0o755)
        }
        return directory
    }

    private func scan(_ directory: URL) -> [String: DiscoveredHarness] {
        let report = HarnessDiscovery.scan(
            homeDirectory: directory, pathEntriesOverride: [directory.path, "/usr/bin", "/bin"])
        return Dictionary(uniqueKeysWithValues: report.harnesses.map { ($0.providerID, $0) })
    }

    @Test("PATH is Terminal's own, whatever startup files print, and a shell that can't be interactive still answers")
    func terminalPATH() throws {
        let interactive =
            #"case "$1" in -ilc) echo "Welcome!"; PATH="/from/zshrc:$PATH"; export PATH; echo hi;; esac; shift"#
        let directory = try folder([
            "shell": interactive + #"; exec /bin/sh -c "$1""#,
            "plain": #"[ "$1" = -lc ] || exit 1; PATH="/from/profile:$PATH"; export PATH; exec /bin/sh -c "$2""#,
        ])
        defer { try? FileManager.default.removeItem(at: directory) }
        for (shell, first) in [("shell", "/from/zshrc"), ("plain", "/from/profile")] {
            let entries = HarnessDiscovery.captureLoginPATH(
                shell: directory.appendingPathComponent(shell).path, homeDirectory: directory, useCache: false)
            #expect(entries.first == first)
            #expect(entries.contains(directory.path + "/.volta/bin"))
        }
    }

    @Test("Kiro, fx and OpenCode say how they are signed in and list their own models, the default first")
    func agentCommands() throws {
        let directory = try folder([
            "kiro-cli": """
            case "$*" in
            --version) echo "kiro-cli 2.1.0";;
            "whoami --format json") echo '{"accountType":"BuilderId","email":"a@b.example"}'; echo 'Profile: x';;
            "chat --list-models --format json") echo '{"models":[{"model_id":"a","model_name":"Ay"},{"model_id":"auto"}],"default_model":"auto"}';;
            esac
            """,
            "fx": """
            case "$*" in
            --version) echo "fx 1.4.0";;
            "status --json") printf '{\\n"auth": "Google"\\n}';;
            "models --json") echo '{"ids":["m1","m2"],"models":[{"id":"m2","name":"Em Two","efforts":["low","max"]}]}';;
            esac
            """,
            "opencode": """
            case "$*" in
            --version) echo "1.9.0";;
            models) echo "Loading models"; echo "anthropic/claude-x"; echo "openrouter/a/b:free";;
            esac
            """,
        ])
        defer { try? FileManager.default.removeItem(at: directory) }
        let found = scan(directory)
        for id in ["kiro", "fx", "opencode"] { #expect(found[id]?.authStatus == .authenticated) }
        #expect(found["kiro"]?.authDetail == nil && found["fx"]?.authDetail == "Google")
        #expect(found["kiro"]?.listedModels.map(\.name) == ["auto", "Ay"])
        #expect(found["fx"]?.listedModels.map(\.id) == ["m1", "m2"])
        #expect(found["fx"]?.listedModels.last?.efforts == [.low, .max])
        #expect(found["opencode"]?.listedModels.map(\.id) == ["anthropic/claude-x", "openrouter/a/b:free"])
    }

    @Test("A signed-out agent says so, and an IDE's launcher is not taken for its agent")
    func signedOutAndWrongProgram() throws {
        let directory = try folder([
            "kiro-cli": #"[ "$1" = --version ] && echo 2.1.0 && exit; echo '{"account":null}'; exit 1"#,
            "fx": #"[ "$1" = --version ] && echo 1.4.0 && exit; echo '{"auth":"missing"}'"#,
            "kiro": "echo 1.0.0", "antigravity": "echo 1.90.0; echo abcdef; echo arm64",
        ])
        defer { try? FileManager.default.removeItem(at: directory) }
        var found = scan(directory)
        #expect(found["kiro"]?.authStatus == .unauthenticated && found["fx"]?.authStatus == .unauthenticated)
        #expect(found["kiro"]?.executablePath.hasSuffix("/kiro-cli") == true)
        #expect(found["antigravity"]?.authStatus == .broken)

        let agent = try folder([
            "agy": #"[ "$1" = --version ] && echo 1.6.1 || echo "Start the Agent Client Protocol (ACP) server""#,
            "antigravity": "echo 1.90.0",
        ])
        defer { try? FileManager.default.removeItem(at: agent) }
        found = scan(agent)
        #expect(found["antigravity"]?.executablePath.hasSuffix("/agy") == true)
        #expect(found["antigravity"]?.authStatus != .broken)
    }

    @Test("An agent that takes too long is never called missing")
    func timeout() {
        #expect {
            try HarnessDiscovery.probe(executable: "/bin/sleep", arguments: ["5"], timeoutSeconds: 0.1)
        } throws: { error in
            if case .timedOut = error as? HarnessDiscovery.ProbeFailure { true } else { false }
        }
        let status = RemoteProviderStatus(
            id: "kiro", title: "Kiro", symbol: "x", isInstalled: true, isEnabled: true,
            authStatus: HarnessAuthStatus.timedOut.rawValue)
        #expect(status.compactStatusLine == "Installed · Didn't answer in time" && status.isReadyToRun)
    }

    /// An ACP agent with settings of its own, which writes down each one it is given.
    private func settingsAgent(refusesGuard: Bool) throws -> URL {
        let directory = try folder([:])
        let file = directory.appendingPathComponent("agent.py")
        try """
        import json, os, sys
        options = {"autopilot": ["on", "off"], "model": ["a", "b"], "effortLevel": ["low", "xhigh"]}
        current = {"autopilot": "on", "model": "a", "effortLevel": "low"}
        def listed(): return {"configOptions": [{"id": k, "currentValue": current[k], "options": [{"value": v} for v in options[k]]} for k in options]}
        for raw in sys.stdin:
            request = json.loads(raw)
            method, params, reply = request["method"], request.get("params", {}), {"result": {}}
            if method == "session/new": reply = {"result": {"sessionId": "s", **listed()}}
            if method == "session/set_config_option":
                if \(refusesGuard ? "True" : "False") and params["value"] == "off": reply = {"error": {"code": -32602, "message": "no"}}
                else: current[params["configId"]] = params["value"]; reply = {"result": listed()}
            if method == "session/set_model": reply = {"error": {"code": -32601, "message": "gone"}}
            if method == "session/prompt":
                print(json.dumps({"jsonrpc": "2.0", "method": "session/update", "params": {"update": {"sessionUpdate": "agent_message_chunk", "content": {"text": json.dumps(current, sort_keys=True)}}}}), flush=True)
            print(json.dumps({"jsonrpc": "2.0", "id": request["id"], **reply}), flush=True)
        """.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    @Test("Guard has an agent ask before it acts, and one that refuses doesn't run")
    func accessOption() async throws {
        let access = HarnessProviderDescriptor.descriptor(forIDOrBinary: "kiro")?.accessOption
        let folder = FileManager.default.temporaryDirectory
        let cases: [(refuses: Bool, mode: HarnessPermissionMode, autopilot: String?)] = [
            (false, .guardMode, "off"), (false, .fullAccess, "on"), (true, .guardMode, nil),
        ]
        for (refuses, mode, autopilot) in cases {
            let agent = try settingsAgent(refusesGuard: refuses)
            defer { try? FileManager.default.removeItem(at: agent.deletingLastPathComponent()) }
            let harness = ACPHarness(
                executablePath: "/usr/bin/python3", arguments: [agent.path], displayName: "Kiro",
                idleTimeoutSeconds: 10,
                accessOption: access)
            let request = HarnessRequest(
                prompt: "go", model: "b", reasoningEffort: .max, workingDirectory: folder, permissionMode: mode)
            var last: HarnessEvent?
            for await event in await harness.start(request: request) { last = event }
            await harness.stop()
            if let autopilot {
                #expect(
                    last
                        == .completed(
                            finalText: #"{"autopilot": "\#(autopilot)", "effortLevel": "xhigh", "model": "b"}"#))
            } else if case .failed(let message) = last {
                #expect(message.contains("Kiro won't ask before it acts"))
            } else {
                Issue.record("ran without asking first: \(String(describing: last))")
            }
        }
    }
}
