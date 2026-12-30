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
            "agy": """
            case "$*" in
            --version) echo "1.6.4";;
            "acp --help") echo "Start the Agent Client Protocol (ACP) server";;
            models) printf 'gemini-next-high\tGemini Next (High)\nother\tOther (Auto)\ngemini-next-low\tGemini Next (Low)\ngemini-next-high\tGemini Next (High)\n';;
            esac
            """,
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
        let models = try #require(found["antigravity"]?.listedModels)
        #expect(models.map(\.id) == ["gemini-next", "other"])
        #expect(models.map(\.name) == ["Gemini Next", "Other (Auto)"])
        #expect(models.first?.efforts == [.low, .high])
        #expect(found["kiro"]?.authDetail == nil && found["fx"]?.authDetail == "Google")
        #expect(found["kiro"]?.listedModels.map(\.name) == ["auto", "Ay"])
        #expect(found["fx"]?.listedModels.map(\.id) == ["m1", "m2"])
        #expect(found["fx"]?.listedModels.last?.efforts == [.low, .max])
        #expect(found["opencode"]?.listedModels.map(\.id) == ["anthropic/claude-x", "openrouter/a/b:free"])
    }

    @Test("Antigravity keeps live names and groups new levels only when the catalog confirms them")
    func antigravityVariants() {
        let listed = AntigravityProfileSupport.listedModels(
            from: """
                gemini-4-neon-deep-think\tNew Name (Deep-Think)
                orchestrator-neon\tOrchestrator (Neon)
                gemini-4-neon-high\tNew Name (High)
                orchestrator-carbon\tOrchestrator (Carbon)
                gemini-4-neon-low\tNew Name (Low)
                gemini-4-neon-auto\tNew Name (Auto)
                """)
        #expect(listed.map(\.id) == ["gemini-4-neon", "orchestrator-neon", "orchestrator-carbon"])
        let models = HarnessModelCatalog().models(for: .acp, agentName: "antigravity", listed: listed)
        #expect(models.map(\.name) == ["New Name", "Orchestrator (Neon)", "Orchestrator (Carbon)"])
        #expect(listed.first?.efforts.map(\.rawValue) == ["low", "high", "deep-think", "auto"])
        #expect(models.first?.defaultEffort == .high)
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
}
