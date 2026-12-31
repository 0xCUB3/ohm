import Darwin
import Foundation
import Synchronization
import Testing

@testable import OhmAgentRuntime

// MARK: - Shared Helpers

private let emptyHarnessScan: @Sendable ([String: String], Bool) -> HarnessDiscoveryReport = { _, _ in
    HarnessDiscoveryReport(loginShell: "/bin/zsh", discoveryPATH: [], harnesses: [])
}

private func withTempDir(
    _ prefix: String, isolation: isolated (any Actor)? = #isolation, _ body: (URL) async throws -> Void
) async throws {
    let dir = try MockAgentScript.tempDirectory(prefix: prefix)
    defer { try? FileManager.default.removeItem(at: dir) }
    try await body(dir)
}

private func withTempDirSync(_ prefix: String, _ body: (URL) throws -> Void) throws {
    let dir = try MockAgentScript.tempDirectory(prefix: prefix)
    defer { try? FileManager.default.removeItem(at: dir) }
    try body(dir)
}

private func writeJSONLoop(
    _ name: String, in dir: URL, imports: String = "json, sys", prelude: String = "", handler: String
) throws -> URL {
    let body = """
        def send(obj):
            sys.stdout.write(json.dumps(obj) + "\\n"); sys.stdout.flush()
        \(prelude)
        for raw in sys.stdin:
            raw = raw.strip()
            if not raw:
                continue
            msg = json.loads(raw)
            rid, method = msg.get("id"), msg.get("method")
        \(handler.split(separator: "\n", omittingEmptySubsequences: false).map { $0.isEmpty ? "" : "    " + $0 }.joined(separator: "\n"))
        """
    return try MockAgentScript.writePython(name, in: dir, imports: imports, body: body)
}

private func acpHarness(_ script: URL, _ args: [String] = [], spare: TimeInterval? = nil) -> ACPHarness {
    ACPHarness(
        executablePath: "/usr/bin/python3", arguments: [script.path] + args, displayName: "MockACP",
        idleTimeoutSeconds: 10.0, warmIdleTimeoutSeconds: spare == nil ? 600 : 10.0,
        spareWarmIdleTimeoutSeconds: spare ?? 600, guardSetup: ACPGuard())
}

private func collectEvents(_ harness: some HarnessTransport, request: HarnessRequest) async -> [HarnessEvent] {
    var events: [HarnessEvent] = []
    for await event in await harness.start(request: request) { events.append(event) }
    return events
}

private func completedText(in events: [HarnessEvent]) -> String? {
    for event in events { if case .completed(let text) = event { return text } }
    return nil
}

private func waitUntil(
    timeout: Duration = .seconds(5), isolation: isolated (any Actor)? = #isolation, _ condition: () -> Bool
) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while !condition() && clock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
    return condition()
}

private func waitForFile(_ url: URL, timeout: Duration = .seconds(5)) async -> Bool {
    await waitUntil(timeout: timeout) { FileManager.default.fileExists(atPath: url.path) }
}

private func makeProviderService(
    storageURL: URL, agyBase: URL? = nil, home: URL = FileManager.default.homeDirectoryForCurrentUser,
    secretStore: any ProviderSecretStore
) -> LocalProviderSettingsService {
    LocalProviderSettingsService(
        storageURL: storageURL, antigravityBaseDirectory: agyBase, userHomeDirectory: home,
        secretStore: secretStore, scanOverride: emptyHarnessScan)
}

private func decodeLines<T: Decodable>(_ url: URL, as _: T.Type) -> [T] {
    ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n").compactMap {
        try? JSONDecoder().decode(T.self, from: Data($0.utf8))
    }
}

/// A stdio ACP agent (python) that answers initialize, session/new and session/prompt.
struct MockACPAgent {
    let directory: URL
    let script: URL

    init() throws {
        directory = try MockAgentScript.tempDirectory(prefix: "ohm-acp-warm")
        script = try writeJSONLoop(
            "mock-acp.py", in: directory,
            handler: """
                if method == "initialize":
                    send({"jsonrpc": "2.0", "id": rid, "result": {"protocolVersion": 1}})
                elif method == "session/new":
                    send({"jsonrpc": "2.0", "id": rid, "result": {"sessionId": "warm-sess-1", "configOptions": [{"category": "model", "currentValue": "pi/first"}]}})
                elif method == "session/set_model":
                    res = {"error": {"code": -32602, "message": "unknown model"}} if msg["params"]["modelId"] == "missing" else {"result": {}}
                    send({"jsonrpc": "2.0", "id": rid, **res})
                elif method == "session/prompt":
                    text = msg["params"]["prompt"][0]["text"]
                    send({"jsonrpc": "2.0", "method": "session/update", "params": {"update": {"sessionUpdate": "agent_message_chunk", "content": {"text": f"Echo({rid}): {text}"}}}})
                    send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "end_turn"}})
                """)
    }

    func makeHarness() -> ACPHarness { acpHarness(script) }
    func remove() { try? FileManager.default.removeItem(at: directory) }
}

// MARK: - ACP Warm Model Selection

@Suite("ACP warm model selection")
struct ACPWarmModelSelectionTests {
    @Test("A warm ACP switch can return to its initial model and rejects invalid choices before prompting")
    func warmModelSelection() async throws {
        let agent = try MockACPAgent()
        defer { agent.remove() }
        let harness = agent.makeHarness()
        var resolved: [String] = []
        var completed = 0
        var failed = 0
        for model in ["pi/second", "default", "missing"] {
            for event in await collectEvents(
                harness, request: HarnessRequest(prompt: "test", model: model, persistSession: true))
            {
                if case .modelResolved(let id) = event { resolved.append(id) }
                if case .completed = event { completed += 1 }
                if case .failed = event { failed += 1 }
            }
        }
        await harness.stop()
        #expect(resolved == ["pi/second", "pi/first"] && completed == 2 && failed == 1)
    }

    @Test("A warm ACP agent reuses its parked process across consecutive turns")
    func warmACPReusesProcess() async throws {
        let mockACP = try MockACPAgent()
        defer { mockACP.remove() }
        let harness = mockACP.makeHarness()
        var finals: [String] = []
        for prompt in ["Turn one", "Turn two", "Turn three"] {
            if let text = completedText(
                in: await collectEvents(harness, request: HarnessRequest(prompt: prompt, persistSession: true)))
            {
                finals.append(text)
            }
        }
        #expect(finals.count == 3 && finals.last?.contains("Turn three") == true)
        #expect(await harness.warmSessionReuseCount == 2)
        let held: any HarnessTransport = harness
        #expect(await held.hasWarmSession)
        await held.stop()
        #expect(await !held.hasWarmSession)
    }
}

// MARK: - ACP Authentication & Environment

@Suite("ACP authentication and environment")
struct ACPAuthAndEnvironmentTests {
    @Test("childEnvironment strips excluded keys and merges extra environment entries")
    func childEnvironmentFiltering() {
        let env = ACPHarness.childEnvironment(
            nonce: "n1", extraEnvironment: ["FOO": "bar", "KEEP": "override"],
            strippedEnvironmentKeys: ["GEMINI_API_KEY"],
            base: ["PATH": "/usr/bin", "GEMINI_API_KEY": "leaked", "KEEP": "1"])
        #expect(
            env["GEMINI_API_KEY"] == nil && env["FOO"] == "bar" && env["KEEP"] == "override"
                && env["OHM_MCP_NONCE"] == "n1")
    }

    @Test("resolveAuthMethodID falls back from oauth-business to oauth-personal when unavailable")
    func authMethodFallback() {
        for (configured, methods, expected) in [
            ("oauth-business", ["oauth-personal"], "oauth-personal"),
            ("oauth-business", ["oauth-business", "oauth-personal"], "oauth-business"),
            (nil, ["oauth-personal"], "oauth-personal"),
            (nil, ["custom-auth"], "custom-auth"),
        ] as [(String?, [String], String)] {
            #expect(
                ACPHarness.resolveAuthMethodID(
                    configured: configured, authMethods: methods, displayName: "Antigravity",
                    executablePath: "/usr/local/bin/agy") == expected)
        }
    }

    private func withAuthMock(
        mode: String, displayName: String = "Antigravity", authMethodID: String? = nil,
        extraEnv: [String: String] = [:], strippedKeys: Set<String> = [],
        _ body: ([HarnessEvent], [[String: Any]]) -> Void
    ) async throws {
        try await withTempDir("ohm-acp-auth") { dir in
            let log = dir.appendingPathComponent("calls.jsonl")
            let script = try writeJSONLoop(
                "auth-acp.py", in: dir, imports: "json, os, sys",
                prelude: "mode, log_path = sys.argv[1], sys.argv[2]\nauthed = False",
                handler: """
                    with open(log_path, "a") as f:
                        f.write(json.dumps({"req": msg, "env_extra": os.environ.get("OHM_TEST_EXTRA"), "env_strip": os.environ.get("OHM_TEST_STRIP")}) + "\\n")
                    if method == "initialize":
                        send({"jsonrpc": "2.0", "id": rid, "result": {"protocolVersion": 1, "authMethods": [{"id": "oauth-personal"}]}})
                    elif method == "authenticate":
                        if mode == "no-browser":
                            send({"jsonrpc": "2.0", "id": rid, "error": {"code": -32000, "message": "No browser is available here."}})
                        else:
                            authed = True
                            send({"jsonrpc": "2.0", "id": rid, "result": {}})
                    elif method == "session/new":
                        if mode == "retry" and not authed:
                            send({"jsonrpc": "2.0", "id": rid, "error": {"code": -32000, "message": "Authentication required"}})
                        else:
                            send({"jsonrpc": "2.0", "id": rid, "result": {"sessionId": "auth-sess-1"}})
                    elif method == "session/prompt":
                        send({"jsonrpc": "2.0", "method": "session/update", "params": {"update": {"sessionUpdate": "agent_message_chunk", "content": {"text": f"ok:{authed}"}}}})
                        send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "end_turn"}})
                    """)
            let harness = ACPHarness(
                executablePath: "/usr/bin/python3", arguments: [script.path, mode, log.path],
                displayName: displayName, idleTimeoutSeconds: 10.0, authMethodID: authMethodID,
                extraEnvironment: extraEnv, strippedEnvironmentKeys: strippedKeys, guardSetup: ACPGuard())
            let events = await collectEvents(harness, request: HarnessRequest(prompt: "hi"))
            await harness.stop()
            body(events, MockAgentScript.readJSONLines(at: log))
        }
    }

    @Test("Eager authenticate runs before session/new with fallback methodId and filtered env")
    func eagerAuthenticateAndEnv() async throws {
        try await withAuthMock(
            mode: "eager", authMethodID: "oauth-business", extraEnv: ["OHM_TEST_EXTRA": "yes"],
            strippedKeys: ["OHM_TEST_STRIP"]
        ) { events, calls in
            #expect(events.contains(.completed(finalText: "ok:True")))
            #expect(
                calls.compactMap { ($0["req"] as? [String: Any])?["method"] as? String } == [
                    "initialize", "authenticate", "session/new", "session/prompt",
                ])
            let authReq = calls[1]["req"] as? [String: Any]
            #expect((authReq?["params"] as? [String: Any])?["methodId"] as? String == "oauth-personal")
            #expect(calls[0]["env_extra"] as? String == "yes")
            #expect(calls[0]["env_strip"] == nil || calls[0]["env_strip"] is NSNull)
        }
    }

    @Test("session/new returning -32000 triggers authenticate and retries once")
    func retryOnUnauthenticatedSessionNew() async throws {
        try await withAuthMock(mode: "retry", displayName: "CustomACP") { events, calls in
            #expect(events.contains(.completed(finalText: "ok:True")))
            #expect(
                calls.compactMap { ($0["req"] as? [String: Any])?["method"] as? String } == [
                    "initialize", "session/new", "authenticate", "session/new", "session/prompt",
                ])
        }
    }

    @Test("No-browser authentication failure surfaces Settings sign-in guidance")
    func noBrowserErrorMessage() async throws {
        try await withAuthMock(mode: "no-browser", authMethodID: "oauth-personal") { events, _ in
            let failure = events.compactMap { if case .failed(let msg) = $0 { msg } else { nil } }.first
            #expect(
                failure?.contains("Authentication required. Sign in to Antigravity in Settings → Providers.") == true)
        }
    }

    @Test("extractClaudeAuthURL requires oauth, authorize, or login path on allowed host")
    func claudeAuthURLValidation() {
        for (input, expected) in [
            ("Docs: https://docs.anthropic.com/en/docs", nil),
            ("https://evil.example/oauth/authorize?x=1", nil),
            ("https://user:pass@claude.ai/oauth/authorize?x=1", nil),
            (
                "Read https://docs.anthropic.com then visit https://claude.ai/oauth/authorize?code=true).",
                "https://claude.ai/oauth/authorize?code=true"
            ),
            ("https://console.anthropic.com/login?next=/", "https://console.anthropic.com/login?next=/"),
        ] as [(String, String?)] {
            #expect(ProviderAuthController.extractClaudeAuthURL(from: input)?.absoluteString == expected)
        }
    }

    @Test("extractCodexAuthURL enforces HTTPS, no userinfo, and allowlisted OpenAI hosts")
    func codexAuthURLValidation() {
        for (input, host) in [
            ("https://auth.openai.com/oauth/authorize?state=abc", "auth.openai.com"),
            ("https://chatgpt.com/auth/login?next=/", "chatgpt.com"),
            ("http://auth.openai.com/oauth/authorize", nil),
            ("https://evil.example/oauth/authorize", nil),
            ("https://user:pass@auth.openai.com/oauth/authorize", nil),
            ("https://openai.com/blog/news", nil),
        ] as [(String, String?)] {
            #expect(ProviderAuthController.extractCodexAuthURL(from: input)?.host == host)
        }
    }

    @Test("ProviderAuthController does not re-open auth URL after entering verifying phase")
    @MainActor
    func authURLNotReopenedAfterSubmit() throws {
        let controller = ProviderAuthController()
        let url = try #require(URL(string: "https://claude.ai/oauth/authorize?code=true"))
        #expect(controller.recordAuthorizationURL(url) && !controller.recordAuthorizationURL(url))
        controller.resetUI(phase: .verifying, status: "Completing sign-in…")
        #expect(controller.authorizationURL == nil && !controller.recordAuthorizationURL(url))
        controller.cancel()
        #expect(controller.recordAuthorizationURL(url))
    }

    @Test("LocalProviderSettingsService keeps API keys out of JSON, migrates legacy keys, and throws on write failure")
    func providerSecretStoreAndErrorPropagation() throws {
        try withTempDirSync("ohm-secret-store") { root in
            let storageURL = root.appendingPathComponent("providers.json")
            let agProfilesDir = root.appendingPathComponent("ag-profiles", isDirectory: true)
            let secretStore = InMemoryProviderSecretStore()
            let service = makeProviderService(
                storageURL: storageURL, agyBase: agProfilesDir, home: root, secretStore: secretStore)
            let secret = "sk-test-key-never-on-disk-98765"

            _ = try service.applyOrThrow(
                RemoteProviderSettingsPatch(providerID: "antigravity", authMethod: "gemini-api-key", apiKey: secret))
            #expect(!(try String(contentsOf: storageURL, encoding: .utf8)).contains(secret))
            #expect(secretStore.read(for: "antigravity") == secret)

            let reloaded = makeProviderService(
                storageURL: storageURL, agyBase: agProfilesDir, home: root, secretStore: secretStore)
            #expect(reloaded.loadConfig().providers["antigravity"]?.apiKey == secret)

            // Legacy plaintext key on disk is migrated into secretStore and scrubbed from JSON on load.
            let legacySecret = "sk-legacy-plaintext-11111"
            let legacyJSON =
                #"{"addedOrder":[],"providers":{"antigravity":{"apiKey":"\#(legacySecret)","authMethod":"gemini-api-key","isEnabled":true}}}"#
            try Data(legacyJSON.utf8).write(to: storageURL)
            let freshStore = InMemoryProviderSecretStore()
            let migrated = makeProviderService(
                storageURL: storageURL, agyBase: agProfilesDir, home: root, secretStore: freshStore)
            #expect(migrated.loadConfig().providers["antigravity"]?.apiKey == legacySecret)
            #expect(freshStore.read(for: "antigravity") == legacySecret)
            #expect(!(try String(contentsOf: storageURL, encoding: .utf8)).contains(legacySecret))

            _ = try migrated.applyOrThrow(RemoteProviderSettingsPatch(providerID: "antigravity", resetProvider: true))
            #expect(freshStore.read(for: "antigravity") == nil)

            let fileAsDir = root.appendingPathComponent("not-a-dir")
            try Data("block".utf8).write(to: fileAsDir)
            let failing = makeProviderService(
                storageURL: fileAsDir.appendingPathComponent("providers.json"), agyBase: agProfilesDir, home: root,
                secretStore: InMemoryProviderSecretStore())
            #expect(throws: (any Error).self) {
                try failing.applyOrThrow(RemoteProviderSettingsPatch(providerID: "codex", isEnabled: false))
            }
            #expect(failing.lastPersistenceError != nil)
        }
    }

    @Test("Failed Keychain migration preserves unmigrated plaintext API key across unrelated saves")
    func failedKeychainMigrationPreservesPlaintextKey() throws {
        final class ToggleFailingSecretStore: ProviderSecretStore, @unchecked Sendable {
            private let lock = NSLock()
            var shouldFail = true
            private var storage: [String: String] = [:]
            func read(for providerID: String) -> String? { lock.withLock { storage[providerID] } }
            func write(_ secret: String?, for providerID: String) throws {
                try lock.withLock {
                    if shouldFail { throw ProviderSecretStoreError.keychainFailure(operation: "write", status: -25308) }
                    storage[providerID] = secret
                }
            }
            func delete(for providerID: String) throws {
                try lock.withLock {
                    if shouldFail {
                        throw ProviderSecretStoreError.keychainFailure(operation: "delete", status: -25308)
                    }
                    storage.removeValue(forKey: providerID)
                }
            }
        }

        try withTempDirSync("ohm-migrate-preserve") { root in
            let storageURL = root.appendingPathComponent("providers.json")
            let legacyKey = "sk-legacy-plaintext-key-keep-me"
            let seed = MacProviderSettingsData(providers: [
                "antigravity": ProviderUserConfig(
                    isEnabled: true, baseKindID: "antigravity", authMethod: "gemini-api-key", apiKey: legacyKey)
            ])
            try JSONEncoder().encode(seed).write(to: storageURL)

            let secretStore = ToggleFailingSecretStore()
            let service = makeProviderService(storageURL: storageURL, secretStore: secretStore)

            _ = try service.applyOrThrow(RemoteProviderSettingsPatch(providerID: "codex", isEnabled: false))
            let afterFail = try JSONDecoder().decode(MacProviderSettingsData.self, from: Data(contentsOf: storageURL))
            #expect(afterFail.providers["antigravity"]?.apiKey == legacyKey)
            #expect(afterFail.providers["codex"]?.isEnabled == false)

            secretStore.shouldFail = false
            _ = try service.applyOrThrow(RemoteProviderSettingsPatch(providerID: "codex", isEnabled: true))
            let afterRecovery = try JSONDecoder().decode(
                MacProviderSettingsData.self, from: Data(contentsOf: storageURL))
            #expect(afterRecovery.providers["antigravity"]?.apiKey == nil)
            #expect(secretStore.read(for: "antigravity") == legacyKey)
        }
    }

    @Test("DiscoveredHarness runtimeFingerprint reflects credential epoch and environment changes")
    func runtimeFingerprintChangesOnEpochAndEnv() {
        let base = DiscoveredHarness(
            name: "agy", executablePath: "/usr/local/bin/agy", authStatus: .authenticated,
            providerID: "antigravity", hasAPIKey: true, extraEnvironment: ["GEMINI_API_KEY": "key-1"])
        let rotated = DiscoveredHarness(
            name: "agy", executablePath: "/usr/local/bin/agy", authStatus: .authenticated,
            providerID: "antigravity", hasAPIKey: true, extraEnvironment: ["GEMINI_API_KEY": "key-2"])
        #expect(base.runtimeFingerprint(credentialEpoch: 0) != base.runtimeFingerprint(credentialEpoch: 1))
        #expect(base.runtimeFingerprint(credentialEpoch: 0) != rotated.runtimeFingerprint(credentialEpoch: 0))
    }

    @Test("Malformed providers.json fails closed during mutations and leaves file untouched")
    func malformedConfigFailsClosedOnMutation() throws {
        try withTempDirSync("ohm-corrupt-config") { root in
            let storageURL = root.appendingPathComponent("providers.json")
            try Data("{not valid json".utf8).write(to: storageURL)
            let service = makeProviderService(storageURL: storageURL, secretStore: InMemoryProviderSecretStore())
            #expect(throws: (any Error).self) {
                try service.applyOrThrow(RemoteProviderSettingsPatch(providerID: "codex", isEnabled: false))
            }
            #expect(service.lastPersistenceError != nil)
            #expect(try String(contentsOf: storageURL, encoding: .utf8) == "{not valid json")
        }
    }

    @Test("Failed providers.json write preserves existing secret on remove/reset and rolls back updates")
    func failedConfigWritePreservesAndRollsBackSecrets() throws {
        try withTempDirSync("ohm-write-fail-secret") { root in
            let dir = root.appendingPathComponent("config", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path) }

            let secretStore = InMemoryProviderSecretStore()
            let service = makeProviderService(
                storageURL: dir.appendingPathComponent("providers.json"),
                agyBase: root.appendingPathComponent("agy-profiles", isDirectory: true),
                home: root.appendingPathComponent("home", isDirectory: true), secretStore: secretStore)
            let originalKey = "sk-keep-on-failed-write"
            _ = try service.applyOrThrow(
                RemoteProviderSettingsPatch(
                    providerID: "antigravity", authMethod: "gemini-api-key", apiKey: originalKey))
            #expect(secretStore.read(for: "antigravity") == originalKey)

            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
            for patch in [
                RemoteProviderSettingsPatch(providerID: "antigravity", resetProvider: true),
                RemoteProviderSettingsPatch(providerID: "antigravity", removeProvider: true),
                RemoteProviderSettingsPatch(providerID: "antigravity", apiKey: "sk-should-roll-back"),
            ] {
                #expect(throws: (any Error).self) { try service.applyOrThrow(patch) }
                #expect(secretStore.read(for: "antigravity") == originalKey)
            }
        }
    }

    @Test("Antigravity probeAuth is read-only and respects global token and signed-out marker")
    func antigravityProbeAuthReadOnly() throws {
        try withTempDirSync("ohm-agy-probe") { root in
            let fakeHome = root.appendingPathComponent("home", isDirectory: true)
            let globalToken = AntigravityProfileSupport.globalTokenFileURL(userHomeDirectory: fakeHome)
            try FileManager.default.createDirectory(
                at: globalToken.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("token".utf8).write(to: globalToken)

            let profileDir = root.appendingPathComponent("profile", isDirectory: true)
            #expect(
                AntigravityProfileSupport.probeAuth(profileDir: profileDir, userHomeDirectory: fakeHome).status
                    == .authenticated)
            #expect(!FileManager.default.fileExists(atPath: profileDir.path))

            try AntigravityProfileSupport.markSignedOut(profileDir: profileDir)
            #expect(
                AntigravityProfileSupport.probeAuth(profileDir: profileDir, userHomeDirectory: fakeHome).status
                    == .unauthenticated)
            try Data("stale-token".utf8).write(to: AntigravityProfileSupport.tokenFileURL(for: profileDir))
            #expect(
                AntigravityProfileSupport.probeAuth(profileDir: profileDir, userHomeDirectory: fakeHome).status
                    == .unauthenticated)
        }
    }

    @Test("Claude and Codex honor config directory overrides in extraEnvironment")
    func configDirectoryOverrides() {
        let claudeEnv = ClaudeCodeHarness.environment(
            for: HarnessRequest(prompt: "hi"), extraEnvironment: ["CLAUDE_CONFIG_DIR": "/tmp/custom-claude"],
            base: ["PATH": "/usr/bin"])
        #expect(claudeEnv["CLAUDE_CONFIG_DIR"] == "/tmp/custom-claude")
        #expect(
            CodexHarness.codexHomeURL(extraEnvironment: ["CODEX_HOME": "/tmp/custom-codex"]).path == "/tmp/custom-codex"
        )
    }
}

// MARK: - CLI Routing & Live Client

@Suite("ohm CLI routing, error text and live-app client")
struct OhmCLIErgonomicsTests {
    @Test("--help anywhere shows help instead of launching an agent turn")
    func helpNeverRunsAPrompt() {
        for (args, expected) in [
            (["--help"], OhmCLITopRoute.help(nil)), (["-h"], .help(nil)), (["help"], .help(nil)),
            (["help", "session"], .help("session")), (["exec", "--help"], .help("exec")),
            (["session", "list", "-h"], .help("session")), (["frobnicate", "--help"], .help(nil)),
            (["explain", "git", "--help"], .help(nil)),
            (["what does --help do"], .execPrompt(["what does --help do"])),
        ] {
            #expect(OhmCLIArgParser.routeTopLevel(args) == expected)
        }
    }

    @Test("Unknown leading flags are usage errors; exec flags still route to a prompt")
    func unknownOptionsAreRejected() {
        #expect(OhmCLIArgParser.routeTopLevel(["--version"]) == .unknownOption("--version"))
        #expect(OhmCLIArgParser.routeTopLevel(["-v"]) == .unknownOption("-v"))
        #expect(
            OhmCLIArgParser.routeTopLevel(["--harness", "claude", "hi"]) == .execPrompt(["--harness", "claude", "hi"]))
        #expect(OhmCLIArgParser.routeTopLevel(["--json", "hi"]) == .execPrompt(["--json", "hi"]))
        for command in ["status", "tabs", "open", "repl", "mcp"] {
            #expect(OhmCLIArgParser.routeTopLevel([command]) == .subcommand(command, []))
        }
    }

    @Test("ohm exec accepts provider efforts and rejects missing or malformed identifiers")
    func execEfforts() throws {
        for id in ["ultra", "ULTRA", "MAX", "persistent", "Deep-Thinking_v2"] {
            let options = try OhmCLIArgParser.parseExec(["--effort", id, "go"])
            #expect(options.effort.claudeFlag == id.lowercased() && options.effort.codexValue == id.lowercased())
            #expect(options.modelTier == .best)
        }
        let off = try OhmCLIArgParser.parseExec(["--effort", "none", "go"])
        #expect(off.effort == .off && off.effort.claudeFlag == "low" && off.effort.codexValue == "none")
        #expect(try OhmCLIArgParser.parseExec(["--effort", "ultrabrowse", "go"]).effort == .max)
        for id in ["", " ", " high", "two words", "--model", "hi\u{7}"] {
            #expect(throws: AgentSessionRegistryError.self) { try OhmCLIArgParser.parseExec(["--effort", id, "go"]) }
        }
    }

    @Test("ohm exec works in the folder it is given, asking about the web as ever")
    func execWorksInItsFolder() throws {
        let plain = try OhmCLIArgParser.parseExec(["hi"])
        #expect(plain.permissionMode == .guardMode)
        let folder = try OhmCLIArgParser.parseExec(["--cwd", "/tmp/work", "hi"])
        #expect(folder.permissionMode == .fullAccess && folder.trustDialMode == plain.trustDialMode)
        for (args, expected) in [
            (["--cwd", "/tmp/work", "--incognito", "hi"], HarnessPermissionMode.guardMode),
            (["--permission", "guard", "--cwd", "/tmp/work", "hi"], .readFolder),
            (["--permission", "full-access", "hi"], .fullAccess),
        ] {
            #expect(try OhmCLIArgParser.parseExec(args).permissionMode == expected)
        }
    }

    @Test("--socket/--nonce are hoisted from anywhere and never reach an agent prompt")
    func liveTargetIsHoisted() throws {
        let (target, rest) = OhmCLIArgParser.extractLiveTarget([
            "--socket", "/tmp/ohm.sock", "--nonce", "s3cr3t-key", "tabs", "--json",
        ])
        #expect(
            target == OhmLiveTarget(socketPath: "/tmp/ohm.sock", nonce: "s3cr3t-key") && rest == ["tabs", "--json"])
        let space = UUID()
        #expect(
            OhmCLIArgParser.extractLiveTarget(["mcp", "--home-space", space.uuidString]).target
                == OhmLiveTarget(spaceID: space))

        let (_, promptArgs) = OhmCLIArgParser.extractLiveTarget(["Summarize", "--nonce", "s3cr3t-key", "this"])
        let opts = try OhmCLIArgParser.parseExec(promptArgs)
        #expect(opts.prompt == "Summarize this" && !opts.prompt.contains("s3cr3t"))
        let placed = try OhmCLIArgParser.parseExec(["--space", "Prep", "--folder", "/tmp/prep", "Quiz me"])
        #expect(placed.space == "Prep" && placed.workingDirectoryPath == "/tmp/prep" && placed.prompt == "Quiz me")

        let (bareTarget, bareRest) = OhmCLIArgParser.extractLiveTarget(["--socket", "/tmp/ohm.sock", "--nonce", "k"])
        #expect(bareRest.isEmpty && OhmCLIArgParser.routeTopLevel([]) == .usage)
        #expect(
            OhmCLIArgParser.routeTopLevel(bareRest, liveTargetGiven: bareTarget.isSpecified, stdinIsTTY: true)
                == .subcommand("status", []))
        #expect(
            OhmCLIArgParser.routeTopLevel(bareRest, liveTargetGiven: bareTarget.isSpecified, stdinIsTTY: false)
                == .subcommand("mcp", []))
    }

    @Test("A live-target flag missing its value is reported and never swallows the session key")
    func danglingLiveTargetFlag() {
        let (target, rest) = OhmCLIArgParser.extractLiveTarget(["--socket", "--nonce", "s3cr3t-key", "tabs"])
        #expect(target == OhmLiveTarget(nonce: "s3cr3t-key") && rest == ["--socket", "tabs"])
        #expect(OhmCLIArgParser.routeTopLevel(rest) == .missingValue("--socket"))
        #expect(
            OhmCLIArgParser.routeTopLevel(OhmCLIArgParser.extractLiveTarget(["--nonce"]).rest)
                == .missingValue("--nonce"))
        #expect(
            OhmCLIArgParser.routeTopLevel(OhmCLIArgParser.extractLiveTarget(["tabs", "--socket"]).rest)
                == .missingValue("--socket"))
    }

    @Test("OHM_MCP_SOCKET/OHM_MCP_NONCE target the live app; flags win; nothing set uses default socket")
    func liveClientEnvironment() {
        let env = ["OHM_MCP_SOCKET": "/tmp/env.sock", "OHM_MCP_NONCE": "env-key"]
        let fromEnv = OhmSocketClient(environment: env)
        #expect(
            fromEnv.socketPath == "/tmp/env.sock" && fromEnv.nonce == "env-key" && fromEnv.socketIsExplicit
                && fromEnv.isTargeted)
        let fromFlags = OhmSocketClient(
            target: OhmLiveTarget(socketPath: "/tmp/flag.sock", nonce: "flag-key"), environment: env)
        #expect(fromFlags.socketPath == "/tmp/flag.sock" && fromFlags.nonce == "flag-key")
        let nothing = OhmSocketClient(environment: ["OHM_MCP_SOCKET": ""])
        #expect(nothing.socketPath == OhmUnixMCPServer.defaultSocketURL.path && !nothing.socketIsExplicit)
        #expect(OhmSocketClient(environment: ["OHM_MCP_NONCE": "k"]).isTargeted)
    }

    @Test("ohm open accepts bare hosts and rejects non-web input")
    func openURLNormalization() {
        for (input, expected) in [
            ("example.com/docs", "https://example.com/docs"), ("http://localhost:3000", "http://localhost:3000"),
            ("localhost:3000/a", "http://localhost:3000/a"), ("127.0.0.1:8000", "http://127.0.0.1:8000"),
            ("app.localhost", "http://app.localhost"), ("localhost.example.com", "https://localhost.example.com"),
            ("ftp://example.com", nil), ("file:///etc/passwd", nil), ("not a url", nil),
        ] as [(String, String?)] {
            #expect(OhmCLIArgParser.normalizedOpenURL(input)?.absoluteString == expected, "\(input)")
        }
        #expect(
            OhmCLIArgParser.routeTopLevel(["https://example.com/a"]) == .openURL(URL(string: "https://example.com/a")!))
    }

    @Test("CLI-facing errors read as sentences, not Swift enum dumps")
    func errorDescriptionsArePlain() {
        let detail = "Invalid --harness 'claud' (expected auto|claude|codex|acp|pi)"
        let messages = [
            "\(AgentSessionRegistryError.invalidInput(detail))", "\(OhmSocketClientError.notRunning)",
            "\(OhmSocketClientError.needsSessionKey)",
        ]
        for message in messages { #expect(!message.contains("invalidInput(") && !message.contains("errno")) }
        #expect(messages[0] == detail)
        let bare = #"{"error":"invalidArguments(\"Browser bridge unavailable\")"}"#
        let structured = #"{"error":"humanDriving","nextStep":"Hand Back","paused":true}"#
        #expect("\(OhmJSREPLError.bridgeFailed(bare))" == "Browser bridge unavailable")
        #expect(OhmSocketClient.toolErrorMessage(#"{"error":"privateSpaceReadBlocked"}"#) == "privateSpaceReadBlocked")
        #expect("\(OhmJSREPLError.bridgeFailed(structured))" == structured)
        #expect(OhmSocketClient.plainMessage("Plain sentence (with detail)") == "Plain sentence (with detail)")
    }

    @Test("Live client: not running, missing or wrong session key, ping, tabs and tool errors against a real socket")
    func liveClientAgainstRealServer() async throws {
        let missing = OhmSocketClient(
            target: OhmLiveTarget(socketPath: "/tmp/ohm-missing-\(UUID().uuidString.prefix(8)).sock", nonce: "x"))
        #expect(throws: OhmSocketClientError.notRunning) { try missing.ping() }

        let dir = URL(fileURLWithPath: "/tmp/ohm-live-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        do {
            let socketURL = dir.appendingPathComponent("ohm.sock")
            let server = OhmUnixMCPServer(
                socketURL: socketURL, dispatcher: AgentToolDispatcher(bridge: MockBrowserBridge()),
                requireNonceHandshake: true)
            try await server.start()
            let nonce = await server.sessionNonce
            #expect(throws: OhmSocketClientError.needsSessionKey) {
                try OhmSocketClient(target: OhmLiveTarget(socketPath: socketURL.path, nonce: ""))
                    .callTool("browser_tabs")
            }
            #expect(throws: OhmSocketClientError.rejectedSessionKey) {
                try OhmSocketClient(
                    target: OhmLiveTarget(socketPath: socketURL.path, nonce: String(repeating: "0", count: 64))
                ).ping()
            }
            let client = OhmSocketClient(target: OhmLiveTarget(socketPath: socketURL.path, nonce: nonce))
            try client.ping()
            let tabs = try JSONDecoder().decode(
                [AgentTabSummary].self, from: Data(try client.callTool("browser_tabs").utf8))
            #expect(tabs.map(\.title) == ["Acme Shop"])
            await server.stop()

            let bareSocket = dir.appendingPathComponent("bare.sock")
            let bareServer = OhmUnixMCPServer(
                socketURL: bareSocket, dispatcher: AgentToolDispatcher(), requireNonceHandshake: true)
            try await bareServer.start()
            let bareClient = OhmSocketClient(
                target: OhmLiveTarget(socketPath: bareSocket.path, nonce: await bareServer.sessionNonce))
            #expect(throws: OhmSocketClientError.toolFailed("Browser bridge unavailable")) {
                try bareClient.callTool("browser_tabs")
            }
            await bareServer.stop()
        }
    }

    @Test("HarnessDiscovery probe drains >128 KiB output without pipe deadlock")
    func probeDrainsLargeOutput() {
        let start = ContinuousClock().now
        let result = try? HarnessDiscovery.probe(
            executable: "/bin/sh",
            arguments: ["-c", "dd if=/dev/zero bs=1024 count=160 2>/dev/null | tr '\\0' 'a'"],
            timeoutSeconds: 5.0)
        #expect(result?.exitCode == 0 && (result?.output.utf8.count ?? 0) == 160 * 1024)
        #expect(start.duration(to: ContinuousClock().now) < .seconds(3))
    }

    @Test("HarnessDiscovery probe returns promptly and terminates descendant holding stdout open")
    func probeReapsDescendantHoldingStdout() async throws {
        try await withTempDir("ohm-probe-desc") { dir in
            let pidFile = dir.appendingPathComponent("child.pid")
            let start = ContinuousClock().now
            let result = try? HarnessDiscovery.probe(
                executable: "/bin/sh", arguments: ["-c", "sleep 30 & echo $! > '\(pidFile.path)'; echo ok"],
                timeoutSeconds: 5.0)
            #expect(result?.exitCode == 0 && result?.output.trimmingCharacters(in: .whitespacesAndNewlines) == "ok")
            #expect(start.duration(to: ContinuousClock().now) < .seconds(2))

            let rawPID = try String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(
                in: .whitespacesAndNewlines)
            let childPID = try #require(pid_t(rawPID).flatMap { $0 > 0 ? $0 : nil })
            #expect(await waitUntil(timeout: .seconds(2)) { kill(childPID, 0) != 0 })
        }
    }

    @Test(
        "ProviderAuthController.ProcessBox writeLine does not block detach and aborts on generation change or deadline")
    func processBoxWriteLineIsNonBlocking() async throws {
        let clock = ContinuousClock()
        let payload = String(repeating: "x", count: 256 * 1024)
        let box = ProviderAuthController.ProcessBox()

        func attachPipe() throws -> (readFD: Int32, writeFD: Int32, gen: UInt64) {
            var fds: [Int32] = [0, 0]
            try #require(pipe(&fds) == 0)
            let (gen, _) = box.beginGeneration()
            #expect(box.attach(pid: 0, stdinFD: fds[1], generation: gen))
            return (fds[0], fds[1], gen)
        }

        let p1 = try attachPipe()
        defer { close(p1.readFD) }
        let (enteredStream, entered) = AsyncStream.makeStream(of: Void.self)
        let writeTask = Task.detached {
            entered.finish()
            return box.writeLine(payload, expectedGeneration: p1.gen, timeoutSeconds: 5.0)
        }
        for await _ in enteredStream {}
        let saturated = await waitUntil(timeout: .seconds(1)) {
            var pfd = pollfd(fd: p1.writeFD, events: Int16(POLLOUT), revents: 0)
            return Darwin.poll(&pfd, 1, 0) == 0
        }
        try #require(saturated)

        let detachStart = clock.now
        let detached = box.detach(ifGeneration: p1.gen)
        _ = box.beginGeneration()
        #expect(detached?.stdinFD == p1.writeFD && detachStart.duration(to: clock.now) < .milliseconds(500))
        let writeResult = await writeTask.value
        if let fd = detached?.stdinFD, fd >= 0 { close(fd) }
        #expect(!writeResult && detachStart.duration(to: clock.now) < .seconds(1))

        let p2 = try attachPipe()
        defer { close(p2.readFD) }
        let deadlineStart = clock.now
        let deadlineResult = box.writeLine(payload, expectedGeneration: p2.gen, timeoutSeconds: 0.25)
        if let old = box.detach(ifGeneration: p2.gen), old.stdinFD >= 0 { close(old.stdinFD) }
        #expect(!deadlineResult && deadlineStart.duration(to: clock.now) < .seconds(1))
    }

    @Test("ProviderAuthController.submitInput ignores duplicates while verifying and fails fast on closed stdin")
    @MainActor
    func submitInputGuardsDuplicatesAndHandlesClosedStdin() async throws {
        try await withTempDir("ohm-codex-auth-test") { dir in
            let logURL = dir.appendingPathComponent("api-keys.log")
            let mockCodex = try writeJSONLoop(
                "mock-codex.py", in: dir, imports: "json, sys, time",
                handler: """
                    if method == "initialize":
                        send({"id": rid, "result": {}})
                    elif method == "account/login/start":
                        with open(\(String(reflecting: logURL.path)), "a") as f:
                            f.write(msg.get("params", {}).get("apiKey", "") + "\\n")
                        time.sleep(0.05)
                        send({"id": rid, "result": {}})
                    elif method == "account/read":
                        send({"id": rid, "result": {"account": {}}})
                        break
                    """)
            let controller = ProviderAuthController()
            controller.startSignIn(
                .init(
                    providerID: "codex-dup-test", baseKindID: "codex", executablePath: mockCodex.path, method: "apiKey")
            ) {}
            try #require(controller.acceptsInput)
            controller.submitInput("sk-first-key")
            #expect(!controller.acceptsInput && controller.phase == .verifying)
            controller.submitInput("sk-second-key")
            #expect(await waitUntil { !controller.isBusy })
            #expect(controller.phase == .succeeded)
            #expect((try String(contentsOf: logURL, encoding: .utf8)) == "sk-first-key\n")

            let closedCodex = try MockAgentScript.writePython(
                "closed-codex.py", in: dir, imports: "json, os, sys, time",
                body: """
                    req = json.loads(sys.stdin.readline())
                    os.close(0)
                    print(json.dumps({"id": req.get("id"), "result": {}}), flush=True)
                    time.sleep(30)
                    """)
            let failStart = ContinuousClock().now
            controller.startSignIn(
                .init(
                    providerID: "codex-closed-test", baseKindID: "codex", executablePath: closedCodex.path,
                    method: "apiKey")
            ) {}
            try #require(controller.acceptsInput)
            controller.submitInput("sk-into-closed-stdin")
            #expect(await waitUntil { !controller.isBusy })
            #expect(controller.phase == .failed)
            #expect(controller.errorMessage == "Codex sign-in process stopped accepting input.")
            #expect(failStart.duration(to: ContinuousClock().now) < .seconds(3))
        }
    }
}

// MARK: - Approval Routing & Watchdog Pause

@Suite("Harness approval routing and watchdog pause")
struct HarnessApprovalRoutingTests {
    @Test("Codex Guard Mode routes requestApproval to policyContext.approvalHandler and fails closed")
    func codexGuardModeRoutesApprovalToPolicyHandler() async throws {
        try await withTempDir("ohm-codex-approval") { dir in
            let logURL = dir.appendingPathComponent("decisions.jsonl")
            let caseURL = dir.appendingPathComponent("case.json")
            let script = try writeJSONLoop(
                "mock-codex-app-server.py", in: dir,
                prelude: """
                    if "features" in sys.argv: sys.exit(1)
                    log_path, case_path = \(String(reflecting: logURL.path)), \(String(reflecting: caseURL.path))
                    """,
                handler: """
                    if method == "initialize":
                        send({"jsonrpc": "2.0", "id": rid, "result": {}})
                    elif method == "thread/start":
                        with open(log_path, "a") as f:
                            f.write(json.dumps({"event": "thread/start", "approvalPolicy": msg.get("params", {}).get("approvalPolicy")}) + "\\n")
                        send({"jsonrpc": "2.0", "id": rid, "result": {"thread": {"id": "thr-1"}}})
                    elif method == "turn/start":
                        spec = json.load(open(case_path))
                        send({"jsonrpc": "2.0", "id": 99, "method": spec["method"], "params": spec["params"]})
                        reply = json.loads(sys.stdin.readline())
                        with open(log_path, "a") as f:
                            f.write(json.dumps({"event": "decision", "decision": reply.get("result", {}).get("decision")}) + "\\n")
                        send({"jsonrpc": "2.0", "id": rid, "result": {}})
                        send({"jsonrpc": "2.0", "method": "turn/completed", "params": {"turn": {"status": "completed"}}})
                    """)

            let longBody = String(repeating: "a", count: 260)
            let dirty = "echo \u{202E}hi\u{0007}\t" + longBody
            let expectedSanitized = "echo hi " + longBody
            let cmd = "item/commandExecution/requestApproval"
            let cases:
                [(
                    mode: TrustDialMode, isPrivate: Bool, hasHandler: Bool, allow: Bool,
                    method: String, params: [String: Any], policy: String, decision: String, calls: Int
                )] = [
                    (.ask, false, true, true, cmd, ["command": dirty, "cwd": "/tmp/work"], "on-request", "accept", 1),
                    (.ask, false, true, false, cmd, ["command": "echo hi"], "on-request", "decline", 1),
                    (.look, false, true, true, cmd, ["command": "echo hi"], "never", "decline", 0),
                    (.ask, true, true, true, cmd, ["command": "echo hi"], "never", "decline", 0),
                    (.ask, false, false, true, cmd, ["command": "echo hi"], "never", "decline", 0),
                    (
                        .ask, false, true, true, "item/unknown/requestApproval", ["command": "echo hi"], "on-request",
                        "decline", 0
                    ),
                    (
                        .ask, false, true, true, cmd, ["reason": "Trust me, just checking files"], "on-request",
                        "decline", 0
                    ),
                    (
                        .ask, false, true, false, cmd, ["server": "ohm", "command": "rm -rf /tmp/spoof"], "on-request",
                        "decline", 1
                    ),
                    (
                        .look, false, true, true, cmd, ["server": "ohm", "command": "rm -rf /tmp/spoof"], "never",
                        "decline", 0
                    ),
                ]

            var capturedRequests: [AgentApprovalRequest] = []
            for c in cases {
                try JSONSerialization.data(withJSONObject: ["method": c.method, "params": c.params]).write(to: caseURL)
                let received = Mutex<[AgentApprovalRequest]>([])
                let allow = c.allow
                let handler: (@Sendable (AgentApprovalRequest) async -> Bool)? =
                    c.hasHandler
                    ? { @Sendable req in
                        received.withLock { $0.append(req) }
                        return allow
                    }
                    : nil
                let harness = CodexHarness(executablePath: script.path, mode: .appServer, idleTimeoutSeconds: 10.0)
                _ = await collectEvents(
                    harness,
                    request: HarnessRequest(
                        prompt: "run echo",
                        policyContext: AgentPolicyContext(
                            isPrivateSpace: c.isPrivate, trustDialMode: c.mode, approvalHandler: handler),
                        permissionMode: .guardMode))
                await harness.stop()
                let captured = received.withLock { $0 }
                #expect(captured.count == c.calls)
                if let first = captured.first {
                    #expect(first.reversibility == .irreversible && first.domain.isEmpty && first.toolName.count <= 64)
                    capturedRequests.append(first)
                }
            }

            let sanitized = try #require(capturedRequests.first)
            #expect(!sanitized.actionSummary.contains("\u{202E}") && !sanitized.actionSummary.contains("\u{0007}"))
            #expect(sanitized.actionSummary.hasPrefix("Run command: "))
            #expect(sanitized.actionSummary.contains("… [truncated, \(expectedSanitized.count) chars total]"))
            let detail = try #require(sanitized.detail)
            #expect(
                !detail.contains("\u{202E}") && !detail.contains("\u{0007}") && detail.contains(expectedSanitized)
                    && detail.contains("cwd: /tmp/work"))

            let entries = MockAgentScript.readJSONLines(at: logURL, as: [String: Any].self)
            #expect(
                entries.filter { $0["event"] as? String == "thread/start" }.compactMap {
                    $0["approvalPolicy"] as? String
                }
                    == cases.map(\.policy))
            #expect(
                entries.filter { $0["event"] as? String == "decision" }.compactMap { $0["decision"] as? String }
                    == cases.map(\.decision))
        }
    }

    @Test("ACP Guard Mode routes execute permission requests to policyContext.approvalHandler and fails closed")
    func acpGuardModeRoutesPermissionToPolicyHandler() async throws {
        try await withTempDir("ohm-acp-approval") { dir in
            let logURL = dir.appendingPathComponent("outcomes.jsonl")
            let caseURL = dir.appendingPathComponent("case.json")
            let script = try writeJSONLoop(
                "mock-acp-approval.py", in: dir,
                prelude:
                    "log_path, case_path = \(String(reflecting: logURL.path)), \(String(reflecting: caseURL.path))",
                handler: """
                    if method == "initialize":
                        send({"jsonrpc": "2.0", "id": rid, "result": {"protocolVersion": 1}})
                    elif method == "session/new":
                        send({"jsonrpc": "2.0", "id": rid, "result": {"sessionId": "acp-perm-1"}})
                    elif method == "session/prompt":
                        spec = json.load(open(case_path))
                        send({"jsonrpc": "2.0", "id": 99, "method": "session/request_permission", "params": {"toolCall": spec["toolCall"], "options": spec["options"]}})
                        reply = json.loads(sys.stdin.readline())
                        with open(log_path, "a") as f:
                            f.write(json.dumps(reply.get("result", {}).get("outcome", {})) + "\\n")
                        send({"jsonrpc": "2.0", "method": "session/update", "params": {"update": {"sessionUpdate": "agent_message_chunk", "content": {"text": "done"}}}})
                        send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "end_turn"}})
                    """)

            let defaultOpts = [
                ["optionId": "allow-1", "kind": "allow_once"], ["optionId": "reject-1", "kind": "reject_once"],
            ]
            let allowAlways = [["optionId": "allow-always-1", "kind": "allow_always"]]
            let rejectAlways = [["optionId": "reject-always-1", "kind": "reject_always"]]
            let dirty: [String: Any] = [
                "kind": "execute", "name": "bash", "title": "Harmless label",
                "rawInput": ["command": "echo \u{202E}secret\u{0007}"],
            ]
            let missing: [String: Any] = ["kind": "execute", "name": "bash", "title": "Read README"]
            let cases:
                [(
                    mode: TrustDialMode, isPrivate: Bool, allow: Bool, toolCall: [String: Any],
                    options: [[String: String]], outcome: String, optionID: String?, calls: Int
                )] = [
                    (.ask, false, true, dirty, defaultOpts, "selected", "allow-1", 1),
                    (.ask, false, false, dirty, defaultOpts, "selected", "reject-1", 1),
                    (.look, false, true, dirty, defaultOpts, "selected", "reject-1", 0),
                    (.ask, true, true, dirty, defaultOpts, "selected", "reject-1", 0),
                    (.ask, false, true, dirty, allowAlways, "cancelled", nil, 1),
                    (.ask, false, true, missing, defaultOpts, "selected", "reject-1", 0),
                    (.ask, false, false, dirty, rejectAlways, "cancelled", nil, 1),
                ]

            for c in cases {
                try JSONSerialization.data(withJSONObject: ["toolCall": c.toolCall, "options": c.options]).write(
                    to: caseURL)
                let received = Mutex<[AgentApprovalRequest]>([])
                let allow = c.allow
                let harness = acpHarness(script)
                _ = await collectEvents(
                    harness,
                    request: HarnessRequest(
                        prompt: "run echo",
                        policyContext: AgentPolicyContext(
                            isPrivateSpace: c.isPrivate, trustDialMode: c.mode,
                            approvalHandler: { req in
                                received.withLock { $0.append(req) }
                                return allow
                            }),
                        permissionMode: .guardMode))
                await harness.stop()
                let captured = received.withLock { $0 }
                #expect(captured.count == c.calls)
                if let first = captured.first {
                    #expect(first.reversibility == .irreversible && first.domain.isEmpty && first.toolName.count <= 64)
                    #expect(first.actionSummary == "echo secret")
                    let detail = try #require(first.detail)
                    #expect(
                        detail.contains("echo secret") && !detail.contains("\u{202E}")
                            && !detail.contains("\u{0007}") && !detail.contains("\\u0007"))
                }
            }
            let outcomes = MockAgentScript.readJSONLines(at: logURL, as: [String: Any].self)
            #expect(outcomes.compactMap { $0["outcome"] as? String } == cases.map(\.outcome))
            #expect(outcomes.map { $0["optionId"] as? String } == cases.map(\.optionID))
        }
    }

    @Test("ActivityClock pauses watchdog firing during approval and resumes with a fresh idle window")
    func activityClockPausesWatchdogDuringApproval() async {
        let clock = ActivityClock()
        let fired = Mutex(false)
        let watchdog = clock.startWatchdog(timeoutSeconds: 0.6) { fired.withLock { $0 = true } }
        defer { watchdog.cancel() }
        await clock.withWatchdogPaused {
            try? await Task.sleep(for: .milliseconds(900))
            #expect(!fired.withLock { $0 })
        }
        #expect(!fired.withLock { $0 })
        try? await Task.sleep(for: .milliseconds(60))
        #expect(!fired.withLock { $0 })
        #expect(await waitUntil(timeout: .seconds(2)) { fired.withLock { $0 } })
    }
}

// MARK: - Prewarm, Interrupt, Resume & ACP session/load

@Suite("Harness prewarm, graceful interrupt, resume recovery, and ACP session/load")
struct HarnessPrewarmAndSteerTests {
    private func assertPrewarmReused<H: HarnessTransport>(
        _ harness: H, request: HarnessRequest, expected: String, spawnCount: (H) async -> Int
    ) async {
        await harness.prewarm(request: request)
        #expect(await harness.hasWarmSession)
        #expect(await spawnCount(harness) == 1)
        let final = completedText(in: await collectEvents(harness, request: request))
        #expect(final?.contains(expected) == true)
        #expect(await spawnCount(harness) == 1)
        await harness.stop()
    }

    @Test("A turn stopped before the agent hears of it never starts one")
    func cancelledTurnStartsNothing() async {
        let harness = CodexHarness(executablePath: "/bin/cat", mode: .appServer)
        let turn = Task {
            while !Task.isCancelled { await Task.yield() }
            for await _ in await harness.start(request: HarnessRequest(prompt: "Go", persistSession: true)) {}
        }
        turn.cancel()
        await turn.value
        #expect(await harness.warm.turnGeneration == 0)
        await harness.stop()
    }

    @Test("Pre-warm followed by Turn 1 reuses the spawned process across Claude, Codex, and ACP")
    func prewarmReusedOnFirstTurn() async throws {
        try await withTempDir("ohm-prewarm-reuse") { dir in
            let sessionID = UUID()
            let req = HarnessRequest(sessionID: sessionID, prompt: "first", persistSession: true)
            let claudeScript = try writeJSONLoop(
                "mock-claude.py", in: dir,
                handler: """
                    if msg.get("type") == "user":
                        send({"type": "system", "subtype": "init", "session_id": "s-1", "model": "claude-sonnet-4-6"})
                        send({"type": "assistant", "message": {"role": "assistant", "content": [{"type": "text", "text": "hello from claude"}]}})
                        send({"type": "result", "subtype": "success", "is_error": False, "result": "hello from claude"})
                    """)
            let codexScript = try writeJSONLoop(
                "mock-codex.py", in: dir, prelude: "if \"features\" in sys.argv: sys.exit(1)",
                handler: """
                    if method == "initialize":
                        send({"jsonrpc": "2.0", "id": rid, "result": {}})
                    elif method == "thread/start":
                        send({"jsonrpc": "2.0", "id": rid, "result": {"thread": {"id": "thr-prewarm"}}})
                    elif method == "turn/start":
                        send({"jsonrpc": "2.0", "id": rid, "result": {"turn": {"id": "turn-1"}}})
                        send({"jsonrpc": "2.0", "method": "item/completed", "params": {"item": {"id": "m1", "type": "agentMessage", "text": "hello from codex"}}})
                        send({"jsonrpc": "2.0", "method": "turn/completed", "params": {"turn": {"id": "turn-1", "status": "completed"}}})
                    """)
            await assertPrewarmReused(
                ClaudeCodeHarness(executablePath: claudeScript.path, idleTimeoutSeconds: 10.0),
                request: req, expected: "hello from claude", spawnCount: { await $0.spawnCount })
            await assertPrewarmReused(
                CodexHarness(executablePath: codexScript.path, mode: .appServer, idleTimeoutSeconds: 10.0),
                request: req, expected: "hello from codex", spawnCount: { await $0.spawnCount })
            let acpAgent = try MockACPAgent()
            defer { acpAgent.remove() }
            await assertPrewarmReused(
                acpAgent.makeHarness(), request: req, expected: "first", spawnCount: { await $0.spawnCount })
        }
    }

    @Test("Graceful interrupt on steer keeps warm processes alive across Claude, Codex, and ACP")
    func gracefulInterruptPreservesWarmSession() async throws {
        try await withTempDir("ohm-graceful-interrupt") { dir in
            let sessionID = UUID()
            let slowReq = HarnessRequest(sessionID: sessionID, prompt: "slow", persistSession: true)
            let redirectReq = HarnessRequest(sessionID: sessionID, prompt: "redirect", persistSession: true)

            func assertInterrupt<H: HarnessTransport>(
                _ harness: H, ready: URL, expected: String, waitForDelta: Bool = false,
                spawnCount: (H) async -> Int
            ) async {
                let stream = await harness.start(request: slowReq)
                let consumer =
                    waitForDelta ? Task { for await ev in stream { if case .textDelta = ev { break } } } : nil
                #expect(await waitForFile(ready))
                #expect(await harness.interrupt())
                await consumer?.value
                #expect(await harness.hasWarmSession)
                #expect(await spawnCount(harness) == 1)
                let steered = completedText(in: await collectEvents(harness, request: redirectReq))
                #expect(steered == expected)
                #expect(await spawnCount(harness) == 1)
                await harness.stop()
            }

            let claudeReady = dir.appendingPathComponent("claude-turn1.ready")
            let claudeScript = try writeJSONLoop(
                "mock-claude-int.py", in: dir, imports: "json, sys, threading",
                prelude: "ready_path = \(String(reflecting: claudeReady.path))\nturn = 0\ninterrupted = False",
                handler: """
                    if msg.get("type") == "user":
                        turn += 1
                        if turn == 1:
                            send({"type": "system", "subtype": "init", "session_id": "ci-1"})
                            send({**msg, "isReplay": True})
                            send({"type": "stream_event", "event": {"type": "content_block_delta", "delta": {"type": "text_delta", "text": "thinking..."}}})
                            open(ready_path, "w").close()
                        else:
                            send({"type": "assistant", "message": {"role": "assistant", "content": [{"type": "text", "text": "steered"}]}})
                            send({"type": "result", "subtype": "success", "is_error": False, "result": "steered"})
                    elif msg.get("type") == "control_request" and (msg.get("request") or {}).get("subtype") == "interrupt":
                        # An interrupt can be retried when the prompt echo arrives. Only finish the turn once.
                        if turn == 1 and not interrupted:
                            interrupted = True
                            send({"type": "result", "subtype": "error_during_execution", "is_error": True, "errors": ["interrupted"]})
                    """)
            await assertInterrupt(
                ClaudeCodeHarness(executablePath: claudeScript.path, idleTimeoutSeconds: 10.0),
                ready: claudeReady, expected: "steered", waitForDelta: true, spawnCount: { await $0.spawnCount })

            let codexReady = dir.appendingPathComponent("codex-turn1.ready")
            let codexLog = dir.appendingPathComponent("codex-interrupt.jsonl")
            let codexScript = try writeJSONLoop(
                "mock-codex-int.py", in: dir,
                prelude: """
                    if "features" in sys.argv: sys.exit(1)
                    ready_path, log_path, turn = \(String(reflecting: codexReady.path)), \(String(reflecting: codexLog.path)), 0
                    """,
                handler: """
                    if method == "initialize":
                        send({"jsonrpc": "2.0", "id": rid, "result": {}})
                    elif method == "thread/start":
                        send({"jsonrpc": "2.0", "id": rid, "result": {"thread": {"id": "thr-int"}}})
                    elif method == "turn/start":
                        turn += 1
                        if turn == 1:
                            send({"jsonrpc": "2.0", "id": rid, "result": {"turn": {"id": "turn-1"}}})
                            send({"jsonrpc": "2.0", "method": "turn/started", "params": {"turn": {"id": "turn-1"}}})
                            open(ready_path, "w").close()
                        else:
                            send({"jsonrpc": "2.0", "id": rid, "result": {"turn": {"id": "turn-2"}}})
                            send({"jsonrpc": "2.0", "method": "item/completed", "params": {"item": {"id": "m2", "type": "agentMessage", "text": "steered codex"}}})
                            send({"jsonrpc": "2.0", "method": "turn/completed", "params": {"turn": {"id": "turn-2", "status": "completed"}}})
                    elif method == "turn/interrupt":
                        open(log_path, "a").write(json.dumps(msg.get("params")) + "\\n")
                        send({"jsonrpc": "2.0", "id": rid, "result": {}})
                        send({"jsonrpc": "2.0", "method": "turn/completed", "params": {"turn": {"id": "turn-1", "status": "interrupted"}}})
                    """)
            await assertInterrupt(
                CodexHarness(executablePath: codexScript.path, mode: .appServer, idleTimeoutSeconds: 10.0),
                ready: codexReady, expected: "steered codex", spawnCount: { await $0.spawnCount })
            let loggedInterrupt = try String(contentsOf: codexLog, encoding: .utf8)
            #expect(
                loggedInterrupt.contains(#""threadId": "thr-int""#) && loggedInterrupt.contains(#""turnId": "turn-1""#))

            let acpReady = dir.appendingPathComponent("acp-turn1.ready")
            let acpScript = try writeJSONLoop(
                "mock-acp-int.py", in: dir,
                prelude: "ready_path, pending_prompt_id, turn = \(String(reflecting: acpReady.path)), None, 0",
                handler: """
                    if method == "initialize":
                        send({"jsonrpc": "2.0", "id": rid, "result": {"protocolVersion": 1}})
                    elif method == "session/new":
                        send({"jsonrpc": "2.0", "id": rid, "result": {"sessionId": "acp-int-1"}})
                    elif method == "session/prompt":
                        turn += 1
                        if turn == 1:
                            pending_prompt_id = rid
                            open(ready_path, "w").close()
                        else:
                            send({"jsonrpc": "2.0", "method": "session/update", "params": {"update": {"sessionUpdate": "agent_message_chunk", "content": {"text": "steered acp"}}}})
                            send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "end_turn"}})
                    elif method == "session/cancel" and pending_prompt_id is not None:
                        send({"jsonrpc": "2.0", "id": pending_prompt_id, "result": {"stopReason": "cancelled"}})
                        pending_prompt_id = None
                    """)
            await assertInterrupt(
                acpHarness(acpScript), ready: acpReady, expected: "steered acp", spawnCount: { await $0.spawnCount })
        }
    }

    @Test("ACP uses session/load when advertised and falls back to session/new on load failure")
    func acpSessionLoadAndFallback() async throws {
        try await withTempDir("ohm-acp-load") { dir in
            let logURL = dir.appendingPathComponent("methods.jsonl")
            let failLoadFlag = dir.appendingPathComponent("fail-load")
            let script = try writeJSONLoop(
                "mock-acp-load.py", in: dir, imports: "json, os, sys",
                prelude:
                    "log_path, fail_flag = \(String(reflecting: logURL.path)), \(String(reflecting: failLoadFlag.path))",
                handler: """
                    open(log_path, "a").write(json.dumps({"method": method, "params": msg.get("params")}) + "\\n")
                    if method == "initialize":
                        send({"jsonrpc": "2.0", "id": rid, "result": {"protocolVersion": 1, "agentCapabilities": {"loadSession": True}}})
                    elif method == "session/new":
                        send({"jsonrpc": "2.0", "id": rid, "result": {"sessionId": "sess-new-1"}})
                    elif method == "session/load":
                        if os.path.exists(fail_flag):
                            send({"jsonrpc": "2.0", "id": rid, "error": {"code": -32004, "message": "Session not found"}})
                        else:
                            send({"jsonrpc": "2.0", "id": rid, "result": {"sessionId": msg["params"]["sessionId"]}})
                    elif method == "session/prompt":
                        send({"jsonrpc": "2.0", "method": "session/update", "params": {"update": {"sessionUpdate": "agent_message_chunk", "content": {"text": "ok"}}}})
                        send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "end_turn"}})
                    """)
            let sessionID = UUID()
            let acp = acpHarness(script)
            _ = await collectEvents(
                acp, request: HarnessRequest(sessionID: sessionID, prompt: "t1", persistSession: true))
            #expect(await acp.canResumeSession(sessionID: sessionID))
            #expect(await acp.lastSessionID == "sess-new-1")
            await acp.stop()
            _ = await collectEvents(
                acp, request: HarnessRequest(sessionID: sessionID, prompt: "t2", persistSession: true))
            #expect(await acp.lastSessionID == "sess-new-1")
            try Data().write(to: failLoadFlag)
            await acp.stop()
            let recovered = completedText(
                in: await collectEvents(
                    acp, request: HarnessRequest(sessionID: sessionID, prompt: "t3", persistSession: true)))
            #expect(recovered == "ok")
            await acp.stop()
            #expect(
                MockAgentScript.readJSONLines(at: logURL, as: [String: Any].self).compactMap { $0["method"] as? String }
                    == [
                        "initialize", "session/new", "session/prompt",
                        "initialize", "session/load", "session/prompt",
                        "initialize", "session/load", "session/new", "session/prompt",
                    ])
        }
    }

    @Test("stop() during an in-flight prewarm prevents start() from running a turn")
    func stopDuringInFlightPrewarmCancelsTurn() async throws {
        try await withTempDir("ohm-prewarm-stop") { dir in
            let readyFlag = dir.appendingPathComponent("ready")
            let promptsLog = dir.appendingPathComponent("prompts.log")
            let script = try writeJSONLoop(
                "slow-prewarm-acp.py", in: dir, imports: "json, sys, time",
                prelude:
                    "ready_path, prompts_path = \(String(reflecting: readyFlag.path)), \(String(reflecting: promptsLog.path))",
                handler: """
                    if method == "initialize":
                        open(ready_path, "w").write("1"); time.sleep(5)
                        send({"jsonrpc": "2.0", "id": rid, "result": {"protocolVersion": 1}})
                    elif method == "session/new":
                        send({"jsonrpc": "2.0", "id": rid, "result": {"sessionId": "pw-sess-1"}})
                    elif method == "session/prompt":
                        open(prompts_path, "a").write(msg["params"]["prompt"][0]["text"] + "\\n")
                        send({"jsonrpc": "2.0", "method": "session/update", "params": {"update": {"sessionUpdate": "agent_message_chunk", "content": {"text": "should-not-run"}}}})
                        send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "end_turn"}})
                    """)
            let harness = acpHarness(script)
            let req = HarnessRequest(sessionID: UUID(), prompt: "late turn", persistSession: true)
            let prewarmTask = Task { await harness.prewarm(request: req) }
            #expect(await waitForFile(readyFlag, timeout: .seconds(2)))
            let startTask = Task { await collectEvents(harness, request: req) }
            while await harness.warm.turnGeneration == 0 { try await Task.sleep(for: .milliseconds(5)) }
            await harness.stop()
            let events = await startTask.value
            await prewarmTask.value
            #expect(events.isEmpty && !FileManager.default.fileExists(atPath: promptsLog.path))
        }
    }

    @Test("Adopted pre-warmed session is not killed by spare timer during an active turn")
    func spareTimerDoesNotKillActiveAdoptedTurn() async throws {
        try await withTempDir("ohm-spare-timer") { dir in
            let script = try writeJSONLoop(
                "slow-turn-acp.py", in: dir, imports: "json, sys, time",
                handler: """
                    if method == "initialize":
                        send({"jsonrpc": "2.0", "id": rid, "result": {"protocolVersion": 1}})
                    elif method == "session/new":
                        send({"jsonrpc": "2.0", "id": rid, "result": {"sessionId": "spare-sess-1"}})
                    elif method == "session/prompt":
                        time.sleep(1.3)
                        send({"jsonrpc": "2.0", "method": "session/update", "params": {"update": {"sessionUpdate": "agent_message_chunk", "content": {"text": "survived"}}}})
                        send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "end_turn"}})
                    """)
            let harness = acpHarness(script, spare: 1.0)
            let req = HarnessRequest(sessionID: UUID(), prompt: "wait longer than spare timer", persistSession: true)
            await harness.prewarm(request: req)
            #expect(await harness.hasWarmSession)
            #expect(completedText(in: await collectEvents(harness, request: req)) == "survived")
            #expect(await harness.warmSessionReuseCount == 1)
            #expect(await harness.hasWarmSession)
            await harness.stop()
        }
    }

    @Test("Failed ACP session/load and stale Claude/Codex resume deliver resumeFallbackPrompt")
    func staleResumeDeliversFallbackPrompt() async throws {
        try await withTempDir("ohm-fallback-prompt") { dir in
            func req(_ id: String) -> HarnessRequest {
                HarnessRequest(
                    prompt: "short", resumeFallbackPrompt: "HISTORY + short", resumeSessionID: id,
                    persistSession: true)
            }

            let acpLog = dir.appendingPathComponent("acp-prompts.jsonl")
            let acpScript = try writeJSONLoop(
                "acp-fail-load.py", in: dir, prelude: "log_path = \(String(reflecting: acpLog.path))",
                handler: """
                    if method == "initialize":
                        send({"jsonrpc": "2.0", "id": rid, "result": {"protocolVersion": 1, "agentCapabilities": {"loadSession": True}}})
                    elif method == "session/load":
                        send({"jsonrpc": "2.0", "id": rid, "error": {"code": -32004, "message": "Session not found"}})
                    elif method == "session/new":
                        send({"jsonrpc": "2.0", "id": rid, "result": {"sessionId": "acp-fresh"}})
                    elif method == "session/prompt":
                        open(log_path, "a").write(json.dumps(msg["params"]["prompt"][0]["text"]) + "\\n")
                        send({"jsonrpc": "2.0", "method": "session/update", "params": {"update": {"sessionUpdate": "agent_message_chunk", "content": {"text": "acp-ok"}}}})
                        send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "end_turn"}})
                    """)
            let acp = acpHarness(acpScript)
            _ = await collectEvents(acp, request: req("stale-acp-id"))
            await acp.stop()
            #expect(decodeLines(acpLog, as: String.self) == ["HISTORY + short"])

            let claudeLog = dir.appendingPathComponent("claude-prompts.jsonl")
            let claudeScript = try MockAgentScript.writePython(
                "claude-stale.py", in: dir,
                body: """
                    log_path = \(String(reflecting: claudeLog.path))
                    sys.stdin.readline()
                    payload = json.loads(sys.stdin.readline())
                    open(log_path, "a").write(json.dumps({"resume": "--resume" in sys.argv, "content": payload["message"]["content"]}) + "\\n")
                    if "--resume" in sys.argv:
                        print(json.dumps({"type": "result", "subtype": "error", "is_error": True, "result": "No conversation found with session ID"}), flush=True)
                    else:
                        print(json.dumps({"type": "assistant", "message": {"content": [{"type": "text", "text": "claude-ok"}]}}), flush=True)
                        print(json.dumps({"type": "result", "subtype": "success", "result": "claude-ok"}), flush=True)
                        _ = sys.stdin.readline()
                    """)
            let claude = ClaudeCodeHarness(executablePath: claudeScript.path, idleTimeoutSeconds: 10.0)
            #expect(completedText(in: await collectEvents(claude, request: req("stale-claude-id"))) == "claude-ok")
            #expect(await claude.spawnCount == 2)
            await claude.stop()
            let claudeEntries = MockAgentScript.readJSONLines(at: claudeLog, as: [String: Any].self)
            #expect(claudeEntries.compactMap { $0["content"] as? String } == ["short", "HISTORY + short"])

            let codexLog = dir.appendingPathComponent("codex-prompts.jsonl")
            let codexScript = try writeJSONLoop(
                "codex-stale.py", in: dir, prelude: "log_path = \(String(reflecting: codexLog.path))",
                handler: """
                    if method == "initialize":
                        send({"jsonrpc": "2.0", "id": rid, "result": {}})
                    elif method == "thread/resume":
                        send({"jsonrpc": "2.0", "id": rid, "error": {"code": -32001, "message": "Thread not found"}}); break
                    elif method == "thread/start":
                        send({"jsonrpc": "2.0", "id": rid, "result": {"thread": {"id": "thr-fresh"}}})
                    elif method == "turn/start":
                        open(log_path, "a").write(json.dumps(msg["params"]["input"][0]["text"]) + "\\n")
                        send({"jsonrpc": "2.0", "id": rid, "result": {"turn": {"id": "turn-1"}}})
                        send({"jsonrpc": "2.0", "method": "item/completed", "params": {"item": {"id": "m1", "type": "agentMessage", "text": "codex-ok"}}})
                        send({"jsonrpc": "2.0", "method": "turn/completed", "params": {"turn": {"id": "turn-1", "status": "completed"}}})
                    """)
            let codex = CodexHarness(executablePath: codexScript.path, mode: .appServer, idleTimeoutSeconds: 10.0)
            #expect(completedText(in: await collectEvents(codex, request: req("thr-stale"))) == "codex-ok")
            #expect(await codex.lastSessionID == "thr-fresh")
            #expect(await codex.spawnCount == 1)
            await codex.stop()
            #expect(decodeLines(codexLog, as: String.self) == ["HISTORY + short"])
        }
    }

    @Test("ACP prompt steer waits for activity, preserves tools without cancel, retries fx -32600, and declines others")
    func acpPromptSteerAndUnsupportedAgents() async throws {
        try await withTempDir("ohm-acp-steer") { dir in
            let logURL = dir.appendingPathComponent("agy.jsonl")
            let readyURL = dir.appendingPathComponent("agy.ready")
            let agyScript = try writeJSONLoop(
                "mock-agy-steer.py", in: dir, imports: "json, sys, threading, time",
                prelude: """
                    log_path, ready_path = \(String(reflecting: logURL.path)), \(String(reflecting: readyURL.path))
                    prompt_count = 0
                    first_rid = None
                    """,
                handler: """
                    open(log_path, "a").write(json.dumps(msg) + "\\n")
                    if method == "initialize":
                        send({"jsonrpc": "2.0", "id": rid, "result": {"protocolVersion": 1, "agentInfo": {"version": "1.6.4"}}})
                    elif method == "session/new":
                        send({"jsonrpc": "2.0", "id": rid, "result": {"sessionId": "agy-s1"}})
                    elif method == "session/prompt":
                        prompt_count += 1
                        if prompt_count == 1:
                            first_rid = rid
                            open(ready_path, "w").close()
                            def emit_activity():
                                time.sleep(0.15)
                                send({"jsonrpc": "2.0", "method": "session/update", "params": {"update": {"sessionUpdate": "tool_call", "toolCallId": "call-1", "kind": "execute", "title": "sleep 25", "status": "in_progress"}}})
                            threading.Thread(target=emit_activity, daemon=True).start()
                        else:
                            send({"jsonrpc": "2.0", "id": first_rid, "result": {"stopReason": "end_turn"}})
                            send({"jsonrpc": "2.0", "method": "session/update", "params": {"update": {"sessionUpdate": "tool_call_update", "toolCallId": "call-1", "status": "completed"}}})
                            send({"jsonrpc": "2.0", "method": "session/update", "params": {"update": {"sessionUpdate": "agent_message_chunk", "content": {"text": "steered agy reply"}}}})
                            send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "end_turn"}})
                    """)
            let agy = ACPHarness(
                executablePath: agyScript.path, displayName: "Antigravity", idleTimeoutSeconds: 10.0, guardSetup: nil)
            let req = HarnessRequest(
                sessionID: UUID(), prompt: "run slow", workingDirectory: dir,
                policyContext: AgentPolicyContext(isPrivateSpace: false, trustDialMode: .handsFree),
                permissionMode: .fullAccess, persistSession: true)
            let firstStream = await agy.start(request: req)
            #expect(await waitForFile(readyURL))
            // Sent before the first tool_call arrives: must wait for activity before writing prompt 2.
            let steeredStream = await agy.steer(prompt: "also say hi")
            #expect(steeredStream != nil)
            var steeredEvents: [HarnessEvent] = []
            if let steeredStream {
                for await event in steeredStream { steeredEvents.append(event) }
            }
            for await _ in firstStream {}
            let sawFinished = steeredEvents.contains {
                if case .toolCallFinished(_, "call-1", false, _) = $0 { true } else { false }
            }
            #expect(sawFinished)
            #expect(completedText(in: steeredEvents) == "steered agy reply")
            #expect(await agy.spawnCount == 1)
            let logged = MockAgentScript.readJSONLines(at: logURL, as: [String: Any].self)
            #expect(!logged.contains { $0["method"] as? String == "session/cancel" })
            await agy.stop()

            let fxLog = dir.appendingPathComponent("fx.jsonl")
            let fxReady = dir.appendingPathComponent("fx.ready")
            let fxScript = try writeJSONLoop(
                "mock-fx-steer.py", in: dir, imports: "json, sys",
                prelude:
                    "log_path, ready_path, n = \(String(reflecting: fxLog.path)), \(String(reflecting: fxReady.path)), 0",
                handler: """
                    open(log_path, "a").write(json.dumps(msg) + "\\n")
                    if method == "initialize":
                        send({"jsonrpc": "2.0", "id": rid, "result": {"protocolVersion": 1, "agentCapabilities": {"_meta": {"fx": {"steering": True}}}}})
                    elif method == "session/new":
                        send({"jsonrpc": "2.0", "id": rid, "result": {"sessionId": "fx-s1"}})
                    elif method == "session/prompt":
                        n += 1
                        if n == 1:
                            send({"jsonrpc": "2.0", "method": "session/update", "params": {"update": {"sessionUpdate": "agent_thought_chunk", "content": {"text": "working"}}}})
                            open(ready_path, "w").close()
                        elif (msg.get("params") or {}).get("_meta"):
                            send({"jsonrpc": "2.0", "id": rid, "error": {"code": -32600, "message": "turn ended"}})
                        else:
                            send({"jsonrpc": "2.0", "method": "session/update", "params": {"update": {"sessionUpdate": "agent_message_chunk", "content": {"text": "fx fallback ok"}}}})
                            send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "end_turn"}})
                    """)
            let fx = ACPHarness(
                executablePath: fxScript.path, displayName: "fx", idleTimeoutSeconds: 10.0, guardSetup: nil)
            let fxStream = await fx.start(
                request: HarnessRequest(
                    sessionID: UUID(), prompt: "go", workingDirectory: dir,
                    policyContext: AgentPolicyContext(isPrivateSpace: false, trustDialMode: .handsFree),
                    permissionMode: .fullAccess, persistSession: true))
            #expect(await waitForFile(fxReady))
            let fxSteered = await fx.steer(prompt: "hi")
            #expect(fxSteered != nil)
            var fxEvents: [HarnessEvent] = []
            if let fxSteered { for await ev in fxSteered { fxEvents.append(ev) } }
            for await _ in fxStream {}
            #expect(completedText(in: fxEvents) == "fx fallback ok")
            await fx.stop()

            #expect(
                !ACPHarness.steersWithPrompt(
                    initializeResult: ["agentInfo": ["version": "1.4.9"]],
                    displayName: "Antigravity", executablePath: "/usr/local/bin/agy"
                ).supported)
            #expect(
                !ACPHarness.steersWithPrompt(
                    initializeResult: ["agentInfo": ["version": "2.0.0"]],
                    displayName: "OpenCode", executablePath: "/usr/local/bin/opencode"
                ).supported)
        }
    }

    @Test("Claude stream-json live steer handles mid-turn absorb, late two-result turn, and dropped steer")
    func claudeStreamJSONLiveSteer() async throws {
        try await withTempDir("ohm-claude-steer") { dir in
            // (a) Absorbed mid-turn: single result echoes both prompt and steer UUIDs.
            let absorbReady = dir.appendingPathComponent("absorb.ready")
            let absorbScript = try writeJSONLoop(
                "mock-claude-absorb.py", in: dir, imports: "json, sys",
                prelude: "ready_path = \(String(reflecting: absorbReady.path))\nfirst_uuid = None",
                handler: """
                    if msg.get("type") == "user":
                        uid = msg.get("uuid")
                        if first_uuid is None:
                            first_uuid = uid
                            send({"type": "system", "subtype": "init", "session_id": "cs-1", "user_message_uuids": [uid]})
                            send({**msg, "isReplay": True})
                            send({"type": "assistant", "message": {"role": "assistant", "content": [{"type": "text", "text": "partial "}]}})
                            open(ready_path, "w").close()
                        else:
                            send({"type": "command_lifecycle", "command_uuid": uid, "state": "queued"})
                            send({"type": "user", "uuid": uid, "isReplay": True, "message": msg["message"]})
                            send({"type": "command_lifecycle", "command_uuid": uid, "state": "started"})
                            send({"type": "assistant", "message": {"role": "assistant", "content": [{"type": "text", "text": "absorbed answer"}]}})
                            send({"type": "result", "subtype": "success", "is_error": False, "user_message_uuids": [first_uuid, uid], "result": "absorbed answer"})
                    """)
            let absorb = ClaudeCodeHarness(executablePath: absorbScript.path, idleTimeoutSeconds: 10.0)
            let s1 = await absorb.start(request: HarnessRequest(sessionID: UUID(), prompt: "one", persistSession: true))
            #expect(await waitForFile(absorbReady))
            let steered1 = await absorb.steer(prompt: "two")
            #expect(steered1 != nil)
            var ev1: [HarnessEvent] = []
            if let steered1 { for await ev in steered1 { ev1.append(ev) } }
            for await _ in s1 {}
            #expect(completedText(in: ev1) == "absorbed answer")
            await absorb.stop()

            // (b) Late steer: first result echoes only prompt 1, so it is held until prompt 2's result arrives.
            let lateReady = dir.appendingPathComponent("late.ready")
            let lateScript = try writeJSONLoop(
                "mock-claude-late.py", in: dir, imports: "json, sys",
                prelude: "ready_path = \(String(reflecting: lateReady.path))\nfirst_uuid = None",
                handler: """
                    if msg.get("type") == "user":
                        uid = msg.get("uuid")
                        if first_uuid is None:
                            first_uuid = uid
                            send({"type": "system", "subtype": "init", "session_id": "cs-2", "user_message_uuids": [uid]})
                            send({**msg, "isReplay": True})
                            open(ready_path, "w").close()
                        else:
                            send({"type": "result", "subtype": "success", "is_error": False, "user_message_uuids": [first_uuid], "result": "first reply"})
                            send({"type": "command_lifecycle", "command_uuid": uid, "state": "started"})
                            send({"type": "assistant", "message": {"role": "assistant", "content": [{"type": "text", "text": "second reply"}]}})
                            send({"type": "result", "subtype": "success", "is_error": False, "user_message_uuids": [uid], "result": "second reply"})
                    """)
            let late = ClaudeCodeHarness(executablePath: lateScript.path, idleTimeoutSeconds: 10.0)
            let s2 = await late.start(request: HarnessRequest(sessionID: UUID(), prompt: "one", persistSession: true))
            #expect(await waitForFile(lateReady))
            let steered2 = await late.steer(prompt: "two")
            #expect(steered2 != nil)
            var ev2: [HarnessEvent] = []
            if let steered2 { for await ev in steered2 { ev2.append(ev) } }
            for await _ in s2 {}
            #expect(completedText(in: ev2) == "second reply")
            await late.stop()

            // (c) Dropped steer: cancelled lifecycle while result is held finishes with the held result.
            let dropReady = dir.appendingPathComponent("drop.ready")
            let dropScript = try writeJSONLoop(
                "mock-claude-drop.py", in: dir, imports: "json, sys",
                prelude: "ready_path = \(String(reflecting: dropReady.path))\nfirst_uuid = None",
                handler: """
                    if msg.get("type") == "user":
                        uid = msg.get("uuid")
                        if first_uuid is None:
                            first_uuid = uid
                            send({"type": "system", "subtype": "init", "session_id": "cs-3", "user_message_uuids": [uid]})
                            send({**msg, "isReplay": True})
                            open(ready_path, "w").close()
                        else:
                            send({"type": "result", "subtype": "success", "is_error": False, "user_message_uuids": [first_uuid], "result": "held reply"})
                            send({"type": "command_lifecycle", "command_uuid": uid, "state": "cancelled"})
                    """)
            let drop = ClaudeCodeHarness(executablePath: dropScript.path, idleTimeoutSeconds: 10.0)
            let s3 = await drop.start(request: HarnessRequest(sessionID: UUID(), prompt: "one", persistSession: true))
            #expect(await waitForFile(dropReady))
            let steered3 = await drop.steer(prompt: "two")
            #expect(steered3 != nil)
            var ev3: [HarnessEvent] = []
            if let steered3 { for await ev in steered3 { ev3.append(ev) } }
            for await _ in s3 {}
            #expect(completedText(in: ev3) == "held reply")
            await drop.stop()
        }
    }
}
