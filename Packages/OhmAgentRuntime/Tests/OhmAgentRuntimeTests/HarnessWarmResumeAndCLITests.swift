import Darwin
import Foundation
import Synchronization
import Testing

@testable import OhmAgentRuntime

/// A stdio ACP agent (python) that answers initialize, session/new and session/prompt, so warm-session reuse
/// runs against a real subprocess.
struct MockACPAgent {
    let directory: URL
    let script: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ohm-acp-warm-\(UUID().uuidString)", isDirectory: true)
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
        ACPHarness(
            executablePath: "/usr/bin/python3", arguments: [script.path], displayName: "MockACP",
            idleTimeoutSeconds: 10.0)
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}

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

    @Test("A warm ACP agent reuses its parked process across consecutive turns")
    func warmACPReusesProcess() async throws {
        let mockACP = try MockACPAgent()
        defer { mockACP.remove() }
        let harness = mockACP.makeHarness()
        var finals: [String] = []
        for prompt in ["Turn one", "Turn two", "Turn three"] {
            for await event in await harness.start(request: HarnessRequest(prompt: prompt, persistSession: true)) {
                if case .completed(let text) = event { finals.append(text) }
            }
        }
        #expect(finals.count == 3)
        #expect(finals.last?.contains("Turn three") == true)
        #expect(await harness.warmSessionReuseCount == 2)
        await harness.stop()
    }
}

@Suite("ACP authentication and environment")
struct ACPAuthAndEnvironmentTests {
    @Test("childEnvironment strips excluded keys and merges extra environment entries")
    func childEnvironmentFiltering() {
        let base = ["PATH": "/usr/bin", "GEMINI_API_KEY": "leaked", "KEEP": "1"]
        let env = ACPHarness.childEnvironment(
            nonce: "n1",
            extraEnvironment: ["FOO": "bar", "KEEP": "override"],
            strippedEnvironmentKeys: ["GEMINI_API_KEY"],
            base: base
        )
        #expect(env["GEMINI_API_KEY"] == nil)
        #expect(env["FOO"] == "bar")
        #expect(env["KEEP"] == "override")
        #expect(env["OHM_MCP_NONCE"] == "n1")
    }

    @Test("resolveAuthMethodID falls back from oauth-business to oauth-personal when unavailable")
    func authMethodFallback() {
        #expect(
            ACPHarness.resolveAuthMethodID(
                configured: "oauth-business",
                authMethods: ["oauth-personal"],
                displayName: "Antigravity",
                executablePath: "/usr/local/bin/agy"
            ) == "oauth-personal")
        #expect(
            ACPHarness.resolveAuthMethodID(
                configured: "oauth-business",
                authMethods: ["oauth-business", "oauth-personal"],
                displayName: "Antigravity",
                executablePath: "/usr/local/bin/agy"
            ) == "oauth-business")
        #expect(
            ACPHarness.resolveAuthMethodID(
                configured: nil,
                authMethods: ["oauth-personal"],
                displayName: "Antigravity",
                executablePath: "/usr/local/bin/agy"
            ) == "oauth-personal")
        #expect(
            ACPHarness.resolveAuthMethodID(
                configured: nil,
                authMethods: ["custom-auth"],
                displayName: "Antigravity",
                executablePath: "/usr/local/bin/agy"
            ) == "custom-auth")
    }

    private func makeAuthMockAgent(mode: String) throws -> (dir: URL, script: URL, log: URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ohm-acp-auth-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let log = dir.appendingPathComponent("calls.jsonl")
        let script = dir.appendingPathComponent("auth-acp.py")
        try """
        #!/usr/bin/env python3
        import json, os, sys
        mode, log_path = sys.argv[1], sys.argv[2]
        authed = False
        def send(obj):
            sys.stdout.write(json.dumps(obj) + "\\n"); sys.stdout.flush()
        for raw in sys.stdin:
            raw = raw.strip()
            if not raw:
                continue
            req = json.loads(raw)
            with open(log_path, "a") as f:
                f.write(json.dumps({"req": req, "env_extra": os.environ.get("OHM_TEST_EXTRA"), "env_strip": os.environ.get("OHM_TEST_STRIP")}) + "\\n")
            rid, method = req.get("id"), req.get("method")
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
        """.write(to: script, atomically: true, encoding: .utf8)
        chmod(script.path, 0o755)
        return (dir, script, log)
    }

    private func loggedCalls(at log: URL) -> [[String: Any]] {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
    }

    @Test("Eager authenticate runs before session/new with fallback methodId and filtered env")
    func eagerAuthenticateAndEnv() async throws {
        let mock = try makeAuthMockAgent(mode: "eager")
        defer { try? FileManager.default.removeItem(at: mock.dir) }
        let harness = ACPHarness(
            executablePath: "/usr/bin/python3",
            arguments: [mock.script.path, "eager", mock.log.path],
            displayName: "Antigravity",
            idleTimeoutSeconds: 10.0,
            authMethodID: "oauth-business",
            extraEnvironment: ["OHM_TEST_EXTRA": "yes"],
            strippedEnvironmentKeys: ["OHM_TEST_STRIP"]
        )
        var events: [HarnessEvent] = []
        for await event in await harness.start(request: HarnessRequest(prompt: "hi")) {
            events.append(event)
        }
        await harness.stop()
        #expect(events.contains(.completed(finalText: "ok:True")))
        let calls = loggedCalls(at: mock.log)
        let methods = calls.compactMap { ($0["req"] as? [String: Any])?["method"] as? String }
        #expect(methods == ["initialize", "authenticate", "session/new", "session/prompt"])
        let authReq = calls[1]["req"] as? [String: Any]
        #expect((authReq?["params"] as? [String: Any])?["methodId"] as? String == "oauth-personal")
        #expect(calls[0]["env_extra"] as? String == "yes")
        #expect(calls[0]["env_strip"] == nil || calls[0]["env_strip"] is NSNull)
    }

    @Test("session/new returning -32000 triggers authenticate and retries once")
    func retryOnUnauthenticatedSessionNew() async throws {
        let mock = try makeAuthMockAgent(mode: "retry")
        defer { try? FileManager.default.removeItem(at: mock.dir) }
        let harness = ACPHarness(
            executablePath: "/usr/bin/python3",
            arguments: [mock.script.path, "retry", mock.log.path],
            displayName: "CustomACP",
            idleTimeoutSeconds: 10.0
        )
        var events: [HarnessEvent] = []
        for await event in await harness.start(request: HarnessRequest(prompt: "hi")) {
            events.append(event)
        }
        await harness.stop()
        #expect(events.contains(.completed(finalText: "ok:True")))
        let methods = loggedCalls(at: mock.log).compactMap { ($0["req"] as? [String: Any])?["method"] as? String }
        #expect(methods == ["initialize", "session/new", "authenticate", "session/new", "session/prompt"])
    }

    @Test("No-browser authentication failure surfaces Settings sign-in guidance")
    func noBrowserErrorMessage() async throws {
        let mock = try makeAuthMockAgent(mode: "no-browser")
        defer { try? FileManager.default.removeItem(at: mock.dir) }
        let harness = ACPHarness(
            executablePath: "/usr/bin/python3",
            arguments: [mock.script.path, "no-browser", mock.log.path],
            displayName: "Antigravity",
            idleTimeoutSeconds: 10.0,
            authMethodID: "oauth-personal"
        )
        var failure: String?
        for await event in await harness.start(request: HarnessRequest(prompt: "hi")) {
            if case .failed(let message) = event { failure = message }
        }
        await harness.stop()
        #expect(
            failure?.contains("Authentication required. Sign in to Antigravity in Settings → Ask → Providers.") == true)
    }

    @Test("extractClaudeAuthURL requires oauth, authorize, or login path on allowed host")
    func claudeAuthURLValidation() {
        #expect(ProviderAuthController.extractClaudeAuthURL(from: "Docs: https://docs.anthropic.com/en/docs") == nil)
        #expect(ProviderAuthController.extractClaudeAuthURL(from: "https://evil.example/oauth/authorize?x=1") == nil)
        #expect(
            ProviderAuthController.extractClaudeAuthURL(from: "https://user:pass@claude.ai/oauth/authorize?x=1") == nil)
        let oauthLine = "Read https://docs.anthropic.com then visit https://claude.ai/oauth/authorize?code=true)."
        #expect(
            ProviderAuthController.extractClaudeAuthURL(from: oauthLine)?.absoluteString
                == "https://claude.ai/oauth/authorize?code=true")
        #expect(
            ProviderAuthController.extractClaudeAuthURL(from: "https://console.anthropic.com/login?next=/")?
                .absoluteString == "https://console.anthropic.com/login?next=/")
    }

    @Test("extractCodexAuthURL enforces HTTPS, no userinfo, and allowlisted OpenAI hosts")
    func codexAuthURLValidation() {
        #expect(
            ProviderAuthController.extractCodexAuthURL(from: "https://auth.openai.com/oauth/authorize?state=abc")?
                .host == "auth.openai.com")
        #expect(
            ProviderAuthController.extractCodexAuthURL(from: "https://chatgpt.com/auth/login?next=/")?
                .host == "chatgpt.com")
        #expect(ProviderAuthController.extractCodexAuthURL(from: "http://auth.openai.com/oauth/authorize") == nil)
        #expect(ProviderAuthController.extractCodexAuthURL(from: "https://evil.example/oauth/authorize") == nil)
        #expect(
            ProviderAuthController.extractCodexAuthURL(from: "https://user:pass@auth.openai.com/oauth/authorize") == nil
        )
        #expect(ProviderAuthController.extractCodexAuthURL(from: "https://openai.com/blog/news") == nil)
    }

    @Test("ProviderAuthController does not re-open auth URL after entering verifying phase")
    @MainActor
    func authURLNotReopenedAfterSubmit() throws {
        let controller = ProviderAuthController()
        let url = try #require(URL(string: "https://claude.ai/oauth/authorize?code=true"))
        #expect(controller.shouldAutoOpenAuthorizationURL())
        #expect(controller.recordAuthorizationURL(url))
        #expect(!controller.shouldAutoOpenAuthorizationURL())
        #expect(!controller.recordAuthorizationURL(url))
        controller.resetUI(phase: .verifying, status: "Completing sign-in…")
        #expect(controller.authorizationURL == nil)
        #expect(!controller.shouldAutoOpenAuthorizationURL())
        controller.cancel()
        #expect(controller.shouldAutoOpenAuthorizationURL())
    }

    @Test("LocalProviderSettingsService keeps API keys out of JSON, migrates legacy keys, and throws on write failure")
    func providerSecretStoreAndErrorPropagation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ohm-secret-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let storageURL = root.appendingPathComponent("providers.json")
        let agProfilesDir = root.appendingPathComponent("ag-profiles", isDirectory: true)
        let secretStore = InMemoryProviderSecretStore()
        let noScan: @Sendable ([String: String], Bool) -> HarnessDiscoveryReport = { _, _ in
            HarnessDiscoveryReport(loginShell: "/bin/zsh", discoveryPATH: [], harnesses: [])
        }
        let service = LocalProviderSettingsService(
            storageURL: storageURL,
            antigravityBaseDirectory: agProfilesDir,
            userHomeDirectory: root,
            secretStore: secretStore,
            scanOverride: noScan
        )
        let secret = "sk-test-key-never-on-disk-98765"

        _ = try service.applyOrThrow(
            RemoteProviderSettingsPatch(
                providerID: "antigravity",
                authMethod: "gemini-api-key",
                apiKey: secret
            )
        )
        let rawJSON = try String(contentsOf: storageURL, encoding: .utf8)
        #expect(!rawJSON.contains(secret))
        #expect(secretStore.read(for: "antigravity") == secret)

        // Reload with shared secret store still resolves the API key.
        let reloaded = LocalProviderSettingsService(
            storageURL: storageURL,
            antigravityBaseDirectory: agProfilesDir,
            userHomeDirectory: root,
            secretStore: secretStore,
            scanOverride: noScan
        )
        #expect(reloaded.loadConfig().providers["antigravity"]?.apiKey == secret)

        // Legacy plaintext key on disk is migrated into secretStore and scrubbed from JSON on load.
        let legacySecret = "sk-legacy-plaintext-11111"
        let legacyJSON = """
            {"addedOrder":[],"providers":{"antigravity":{"apiKey":"\(legacySecret)","authMethod":"gemini-api-key","isEnabled":true}}}
            """
        try Data(legacyJSON.utf8).write(to: storageURL)
        let freshStore = InMemoryProviderSecretStore()
        let migrated = LocalProviderSettingsService(
            storageURL: storageURL,
            antigravityBaseDirectory: agProfilesDir,
            userHomeDirectory: root,
            secretStore: freshStore,
            scanOverride: noScan
        )
        #expect(migrated.loadConfig().providers["antigravity"]?.apiKey == legacySecret)
        #expect(freshStore.read(for: "antigravity") == legacySecret)
        let scrubbedJSON = try String(contentsOf: storageURL, encoding: .utf8)
        #expect(!scrubbedJSON.contains(legacySecret))

        // Deleting/resetting removes the secret from secretStore.
        _ = try migrated.applyOrThrow(RemoteProviderSettingsPatch(providerID: "antigravity", resetProvider: true))
        #expect(freshStore.read(for: "antigravity") == nil)

        // Unwritable path (directory exists as a regular file) throws instead of swallowing errors.
        let fileAsDir = root.appendingPathComponent("not-a-dir")
        try Data("block".utf8).write(to: fileAsDir)
        let failing = LocalProviderSettingsService(
            storageURL: fileAsDir.appendingPathComponent("providers.json"),
            antigravityBaseDirectory: agProfilesDir,
            userHomeDirectory: root,
            secretStore: InMemoryProviderSecretStore(),
            scanOverride: noScan
        )
        #expect(throws: (any Error).self) {
            try failing.applyOrThrow(RemoteProviderSettingsPatch(providerID: "codex", isEnabled: false))
        }
        #expect(failing.lastPersistenceError != nil)
    }

    @Test("Failed Keychain migration preserves unmigrated plaintext API key across unrelated saves")
    func failedKeychainMigrationPreservesPlaintextKey() throws {
        final class ToggleFailingSecretStore: ProviderSecretStore, @unchecked Sendable {
            private let lock = NSLock()
            var shouldFail = true
            private var storage: [String: String] = [:]

            func read(for providerID: String) -> String? {
                lock.withLock { storage[providerID] }
            }

            func write(_ secret: String?, for providerID: String) throws {
                try lock.withLock {
                    if shouldFail {
                        throw ProviderSecretStoreError.keychainFailure(operation: "write", status: -25308)
                    }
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

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ohm-migrate-preserve-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let storageURL = root.appendingPathComponent("providers.json")
        let legacyKey = "sk-legacy-plaintext-key-keep-me"
        let seed = MacProviderSettingsData(
            providers: [
                "antigravity": ProviderUserConfig(
                    isEnabled: true,
                    baseKindID: "antigravity",
                    authMethod: "gemini-api-key",
                    apiKey: legacyKey
                )
            ]
        )
        try JSONEncoder().encode(seed).write(to: storageURL)

        let secretStore = ToggleFailingSecretStore()
        let service = LocalProviderSettingsService(
            storageURL: storageURL,
            secretStore: secretStore,
            scanOverride: { _, _ in HarnessDiscoveryReport(loginShell: "/bin/zsh", discoveryPATH: [], harnesses: []) }
        )

        // Unrelated patch while Keychain is failing must preserve the unmigrated plaintext key on disk.
        _ = try service.applyOrThrow(RemoteProviderSettingsPatch(providerID: "codex", isEnabled: false))
        let persistedAfterFail = try JSONDecoder().decode(
            MacProviderSettingsData.self, from: Data(contentsOf: storageURL))
        #expect(persistedAfterFail.providers["antigravity"]?.apiKey == legacyKey)
        #expect(persistedAfterFail.providers["codex"]?.isEnabled == false)

        // Once Keychain recovers, a subsequent save retries migration and scrubs plaintext from disk.
        secretStore.shouldFail = false
        _ = try service.applyOrThrow(RemoteProviderSettingsPatch(providerID: "codex", isEnabled: true))
        let persistedAfterRecovery = try JSONDecoder().decode(
            MacProviderSettingsData.self, from: Data(contentsOf: storageURL))
        #expect(persistedAfterRecovery.providers["antigravity"]?.apiKey == nil)
        #expect(secretStore.read(for: "antigravity") == legacyKey)
    }

    @Test("DiscoveredHarness runtimeFingerprint reflects credential epoch and environment changes")
    func runtimeFingerprintChangesOnEpochAndEnv() {
        let base = DiscoveredHarness(
            name: "agy",
            executablePath: "/usr/local/bin/agy",
            authStatus: .authenticated,
            providerID: "antigravity",
            hasAPIKey: true,
            extraEnvironment: ["GEMINI_API_KEY": "key-1"]
        )
        let rotated = DiscoveredHarness(
            name: "agy",
            executablePath: "/usr/local/bin/agy",
            authStatus: .authenticated,
            providerID: "antigravity",
            hasAPIKey: true,
            extraEnvironment: ["GEMINI_API_KEY": "key-2"]
        )
        #expect(base.runtimeFingerprint(credentialEpoch: 0) != base.runtimeFingerprint(credentialEpoch: 1))
        #expect(base.runtimeFingerprint(credentialEpoch: 0) != rotated.runtimeFingerprint(credentialEpoch: 0))
    }

    @Test("Malformed providers.json fails closed during mutations and leaves file untouched")
    func malformedConfigFailsClosedOnMutation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ohm-corrupt-config-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let storageURL = root.appendingPathComponent("providers.json")
        let corruptPayload = "{not valid json"
        try Data(corruptPayload.utf8).write(to: storageURL)

        let service = LocalProviderSettingsService(
            storageURL: storageURL,
            secretStore: InMemoryProviderSecretStore(),
            scanOverride: { _, _ in HarnessDiscoveryReport(loginShell: "/bin/zsh", discoveryPATH: [], harnesses: []) }
        )

        #expect(throws: (any Error).self) {
            try service.applyOrThrow(RemoteProviderSettingsPatch(providerID: "codex", isEnabled: false))
        }
        #expect(service.lastPersistenceError != nil)
        #expect(try String(contentsOf: storageURL, encoding: .utf8) == corruptPayload)
    }

    @Test("Failed providers.json write preserves existing secret on remove/reset and rolls back updates")
    func failedConfigWritePreservesAndRollsBackSecrets() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ohm-write-fail-secret-\(UUID().uuidString)", isDirectory: true)
        let dir = root.appendingPathComponent("config", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            try? FileManager.default.removeItem(at: root)
        }

        let storageURL = dir.appendingPathComponent("providers.json")
        let agyBase = root.appendingPathComponent("agy-profiles", isDirectory: true)
        let fakeHome = root.appendingPathComponent("home", isDirectory: true)
        let secretStore = InMemoryProviderSecretStore()
        let service = LocalProviderSettingsService(
            storageURL: storageURL,
            antigravityBaseDirectory: agyBase,
            userHomeDirectory: fakeHome,
            secretStore: secretStore,
            scanOverride: { _, _ in HarnessDiscoveryReport(loginShell: "/bin/zsh", discoveryPATH: [], harnesses: []) }
        )

        let originalKey = "sk-keep-on-failed-write"
        _ = try service.applyOrThrow(
            RemoteProviderSettingsPatch(
                providerID: "antigravity",
                authMethod: "gemini-api-key",
                apiKey: originalKey
            )
        )
        #expect(secretStore.read(for: "antigravity") == originalKey)

        // Make config directory read-only so atomic write to providers.json fails while .providers.lock exists.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)

        #expect(throws: (any Error).self) {
            try service.applyOrThrow(RemoteProviderSettingsPatch(providerID: "antigravity", resetProvider: true))
        }
        #expect(secretStore.read(for: "antigravity") == originalKey)

        #expect(throws: (any Error).self) {
            try service.applyOrThrow(RemoteProviderSettingsPatch(providerID: "antigravity", removeProvider: true))
        }
        #expect(secretStore.read(for: "antigravity") == originalKey)

        #expect(throws: (any Error).self) {
            try service.applyOrThrow(
                RemoteProviderSettingsPatch(providerID: "antigravity", apiKey: "sk-should-roll-back"))
        }
        #expect(secretStore.read(for: "antigravity") == originalKey)
    }

    @Test("Antigravity probeAuth is read-only and respects global token and signed-out marker")
    func antigravityProbeAuthReadOnly() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ohm-agy-probe-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fakeHome = root.appendingPathComponent("home", isDirectory: true)
        let globalToken = AntigravityProfileSupport.globalTokenFileURL(userHomeDirectory: fakeHome)
        try FileManager.default.createDirectory(
            at: globalToken.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("token".utf8).write(to: globalToken)

        let profileDir = root.appendingPathComponent("profile", isDirectory: true)
        let result = AntigravityProfileSupport.probeAuth(profileDir: profileDir, userHomeDirectory: fakeHome)
        #expect(result.status == .authenticated)
        #expect(!FileManager.default.fileExists(atPath: profileDir.path))

        AntigravityProfileSupport.markSignedOut(profileDir: profileDir)
        let afterSignOut = AntigravityProfileSupport.probeAuth(profileDir: profileDir, userHomeDirectory: fakeHome)
        #expect(afterSignOut.status == .unauthenticated)

        // Signed-out marker stays authoritative even if a stale profile token file exists.
        try Data("stale-token".utf8).write(to: AntigravityProfileSupport.tokenFileURL(for: profileDir))
        let withStaleToken = AntigravityProfileSupport.probeAuth(profileDir: profileDir, userHomeDirectory: fakeHome)
        #expect(withStaleToken.status == .unauthenticated)
    }

    @Test("Claude and Codex honor config directory overrides in extraEnvironment")
    func configDirectoryOverrides() {
        let req = HarnessRequest(prompt: "hi")
        let claudeEnv = ClaudeCodeHarness.environment(
            for: req,
            extraEnvironment: ["CLAUDE_CONFIG_DIR": "/tmp/custom-claude"],
            base: ["PATH": "/usr/bin"]
        )
        #expect(claudeEnv["CLAUDE_CONFIG_DIR"] == "/tmp/custom-claude")

        let codexHome = CodexHarness.codexHomeURL(extraEnvironment: ["CODEX_HOME": "/tmp/custom-codex"])
        #expect(codexHome.path == "/tmp/custom-codex")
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
        let mdn = tab(
            "Array.prototype.sort() - MDN",
            "https://developer.mozilla.org/en-US/docs/Web/JavaScript/Reference/Global_Objects/Array/sort")
        let apple = tab(
            "sort(by:) | Apple Developer", "https://developer.apple.com/documentation/swift/array/sort(by:)")
        let secret = tab("Bank statement", "https://bank.example.com/statements/2026-11", isPrivate: true)
        let hugeTree = (0..<4000).map { "[e\($0)] button \"Row \($0)\"" }.joined(separator: "\n")
        let snapshot = AgentSnapshotResult(
            tree: hugeTree, diff: "", generation: 7, url: pr.urlString, title: pr.title, refsCount: 4000)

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
        let prompt = await OhmContextLayer.buildSystemPrompt(
            prompt: "Diff A and B", activeTab: active, attachedTabs: [first, second])
        #expect(prompt.contains("- Attached tabs (2 total):"))
        #expect(prompt.contains("Spec A (https://example.com/a)"))
        #expect(prompt.contains("Spec B (https://example.com/b)"))
    }

    @Test("A Private Space or Private active tab drops every attached tab and the snapshot")
    func privateSpaceRefusesAllTabs() async {
        let pr = tab("Pull Request #42", "https://github.com/acme/ohm/pull/42", active: true)
        let docs = tab("Docs", "https://developer.apple.com")
        let snapshot = AgentSnapshotResult(
            tree: "[e1] button \"Merge\"", diff: "", generation: 1, url: pr.urlString, title: pr.title, refsCount: 1)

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
        #expect(
            OhmCLIArgParser.routeTopLevel(["--harness", "claude", "hi"]) == .execPrompt(["--harness", "claude", "hi"]))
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
        #expect(
            OhmCLIArgParser.routeTopLevel(bareRest, liveTargetGiven: bareTarget.isSpecified, stdinIsTTY: true)
                == .subcommand("status", []))
        #expect(
            OhmCLIArgParser.routeTopLevel(bareRest, liveTargetGiven: bareTarget.isSpecified, stdinIsTTY: false)
                == .subcommand("mcp", []))
        #expect(OhmCLIArgParser.routeTopLevel([]) == .usage)
    }

    @Test("A live-target flag missing its value is reported and never swallows the session key")
    func danglingLiveTargetFlag() {
        let (target, rest) = OhmCLIArgParser.extractLiveTarget(["--socket", "--nonce", "s3cr3t-key", "tabs"])
        #expect(target == OhmLiveTarget(nonce: "s3cr3t-key"))
        #expect(rest == ["--socket", "tabs"])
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
        #expect(fromEnv.socketPath == "/tmp/env.sock")
        #expect(fromEnv.nonce == "env-key")
        #expect(fromEnv.socketIsExplicit && fromEnv.isTargeted)

        let fromFlags = OhmSocketClient(
            target: OhmLiveTarget(socketPath: "/tmp/flag.sock", nonce: "flag-key"), environment: env)
        #expect(fromFlags.socketPath == "/tmp/flag.sock")
        #expect(fromFlags.nonce == "flag-key")

        let nothing = OhmSocketClient(environment: ["OHM_MCP_SOCKET": ""])
        #expect(nothing.socketPath == OhmUnixMCPServer.defaultSocketURL.path)
        #expect(!nothing.socketIsExplicit)
        #expect(OhmSocketClient(environment: ["OHM_MCP_NONCE": "k"]).isTargeted)
    }

    @Test("ohm open accepts bare hosts and rejects non-web input")
    func openURLNormalization() {
        #expect(OhmCLIArgParser.normalizedOpenURL("example.com/docs")?.absoluteString == "https://example.com/docs")
        #expect(OhmCLIArgParser.normalizedOpenURL("http://localhost:3000")?.absoluteString == "http://localhost:3000")
        // Loopback dev servers rarely speak TLS.
        #expect(OhmCLIArgParser.normalizedOpenURL("localhost:3000/a")?.absoluteString == "http://localhost:3000/a")
        #expect(OhmCLIArgParser.normalizedOpenURL("127.0.0.1:8000")?.absoluteString == "http://127.0.0.1:8000")
        #expect(OhmCLIArgParser.normalizedOpenURL("app.localhost")?.absoluteString == "http://app.localhost")
        #expect(
            OhmCLIArgParser.normalizedOpenURL("localhost.example.com")?.absoluteString
                == "https://localhost.example.com")
        #expect(OhmCLIArgParser.normalizedOpenURL("ftp://example.com") == nil)
        #expect(OhmCLIArgParser.normalizedOpenURL("file:///etc/passwd") == nil)
        #expect(OhmCLIArgParser.normalizedOpenURL("not a url") == nil)
        #expect(
            OhmCLIArgParser.routeTopLevel(["https://example.com/a"]) == .openURL(URL(string: "https://example.com/a")!))
    }

    @Test("CLI-facing errors read as sentences, not Swift enum dumps")
    func errorDescriptionsArePlain() {
        let messages = [
            "\(AgentSessionRegistryError.invalidInput("Invalid --harness 'claud' (expected auto|claude|codex|acp)"))",
            "\(OhmSocketClientError.notRunning)",
            "\(OhmSocketClientError.needsSessionKey)",
        ]
        for message in messages {
            #expect(!message.contains("invalidInput("))
            #expect(!message.contains("errno"))
        }
        #expect(messages[0] == "Invalid --harness 'claud' (expected auto|claude|codex|acp)")

        let bare = #"{"error":"invalidArguments(\"Browser bridge unavailable\")"}"#
        #expect("\(OhmJSREPLError.bridgeFailed(bare))" == "Browser bridge unavailable")
        #expect(OhmSocketClient.toolErrorMessage(#"{"error":"privateSpaceReadBlocked"}"#) == "privateSpaceReadBlocked")
        let structured = #"{"error":"humanDriving","nextStep":"Hand Back","paused":true}"#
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
        let socketURL = dir.appendingPathComponent("ohm.sock")
        let server = OhmUnixMCPServer(
            socketURL: socketURL,
            dispatcher: AgentToolDispatcher(bridge: MockBrowserBridge()),
            requireNonceHandshake: true
        )
        try await server.start()
        let nonce = await server.sessionNonce

        let noKey = OhmSocketClient(target: OhmLiveTarget(socketPath: socketURL.path, nonce: ""))
        #expect(throws: OhmSocketClientError.needsSessionKey) { try noKey.callTool("browser_tabs") }
        let wrongKey = OhmSocketClient(
            target: OhmLiveTarget(socketPath: socketURL.path, nonce: String(repeating: "0", count: 64)))
        #expect(throws: OhmSocketClientError.rejectedSessionKey) { try wrongKey.ping() }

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

    @Test("HarnessDiscovery probe drains >128 KiB output without pipe deadlock")
    func probeDrainsLargeOutput() {
        let clock = ContinuousClock()
        let start = clock.now
        let result = HarnessDiscovery.runProbeWithStatus(
            executable: "/bin/sh",
            arguments: ["-c", "dd if=/dev/zero bs=1024 count=160 2>/dev/null | tr '\\0' 'a'"],
            timeoutSeconds: 5.0
        )
        let elapsed = start.duration(to: clock.now)
        #expect(result?.exitCode == 0)
        #expect((result?.output.utf8.count ?? 0) == 160 * 1024)
        #expect(elapsed < .seconds(3))
    }

    @Test("HarnessDiscovery probe returns promptly and terminates descendant holding stdout open")
    func probeReapsDescendantHoldingStdout() throws {
        let pidFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-probe-desc-\(UUID().uuidString).pid")
        defer { try? FileManager.default.removeItem(at: pidFile) }

        let clock = ContinuousClock()
        let start = clock.now
        let result = HarnessDiscovery.runProbeWithStatus(
            executable: "/bin/sh",
            arguments: ["-c", "sleep 30 & echo $! > '\(pidFile.path)'; echo ok"],
            timeoutSeconds: 5.0
        )
        let elapsed = start.duration(to: clock.now)

        #expect(result?.exitCode == 0)
        #expect(result?.output.trimmingCharacters(in: .whitespacesAndNewlines) == "ok")
        #expect(elapsed < .seconds(2))

        let rawPID = try String(contentsOf: pidFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let childPID = pid_t(rawPID)
        try #require(childPID != nil && childPID! > 0)
        // Allow launchd a brief moment to reap the reparented descendant after SIGKILL.
        let reapDeadline = clock.now.advanced(by: .seconds(2))
        while kill(childPID!, 0) == 0 && clock.now < reapDeadline {
            usleep(10_000)
        }
        #expect(kill(childPID!, 0) != 0)
    }

    @Test(
        "ProviderAuthController.ProcessBox writeLine does not block detach and aborts on generation change or deadline")
    func processBoxWriteLineIsNonBlocking() async throws {
        let clock = ContinuousClock()
        let payload = String(repeating: "x", count: 256 * 1024)

        // Generation advance aborts a stalled write without deadlocking detach().
        var fds1: [Int32] = [0, 0]
        try #require(pipe(&fds1) == 0)
        defer { close(fds1[0]) }
        let box = ProviderAuthController.ProcessBox()
        let (gen1, _) = box.beginGeneration()
        #expect(box.attach(pid: 0, stdinFD: fds1[1], generation: gen1))

        let (enteredStream, enteredContinuation) = AsyncStream.makeStream(of: Void.self)
        let writeTask = Task.detached {
            enteredContinuation.finish()
            return box.writeLine(payload, expectedGeneration: gen1, timeoutSeconds: 5.0)
        }
        for await _ in enteredStream {}
        // Wait until writeLine has saturated the pipe buffer so detach() runs mid-write.
        let saturateDeadline = clock.now.advanced(by: .seconds(1))
        var pipeSaturated = false
        while clock.now < saturateDeadline {
            var pfd = pollfd(fd: fds1[1], events: Int16(POLLOUT), revents: 0)
            let ready = Darwin.poll(&pfd, 1, 0)
            if ready == 0 {
                pipeSaturated = true
                break
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(pipeSaturated)

        let detachStart = clock.now
        let detached = box.detach(ifGeneration: gen1)
        _ = box.beginGeneration()
        let detachElapsed = detachStart.duration(to: clock.now)
        #expect(detached?.stdinFD == fds1[1])
        #expect(detachElapsed < .milliseconds(500))

        let writeResult = await writeTask.value
        let totalElapsed = detachStart.duration(to: clock.now)
        if let fd = detached?.stdinFD, fd >= 0 { close(fd) }
        #expect(!writeResult)
        #expect(totalElapsed < .seconds(1))

        // Deadline expires promptly when pipe buffer stays full.
        var fds2: [Int32] = [0, 0]
        try #require(pipe(&fds2) == 0)
        defer { close(fds2[0]) }
        let (gen2, _) = box.beginGeneration()
        #expect(box.attach(pid: 0, stdinFD: fds2[1], generation: gen2))

        let deadlineStart = clock.now
        let deadlineResult = box.writeLine(payload, expectedGeneration: gen2, timeoutSeconds: 0.25)
        let deadlineElapsed = deadlineStart.duration(to: clock.now)
        if let old = box.detach(ifGeneration: gen2), old.stdinFD >= 0 { close(old.stdinFD) }
        #expect(!deadlineResult)
        #expect(deadlineElapsed < .seconds(1))
    }

    @Test("ProviderAuthController.submitInput ignores duplicates while verifying and fails fast on closed stdin")
    @MainActor
    func submitInputGuardsDuplicatesAndHandlesClosedStdin() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ohm-codex-auth-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Duplicate submitInput calls while !acceptsInput are ignored and never restart the flow.
        let logURL = dir.appendingPathComponent("api-keys.log")
        let mockCodex = dir.appendingPathComponent("mock-codex.py")
        try """
        #!/usr/bin/env python3
        import json, sys, time
        for raw in sys.stdin:
            req = json.loads(raw)
            method, rid = req.get("method"), req.get("id")
            if method == "initialize":
                print(json.dumps({"id": rid, "result": {}}), flush=True)
            elif method == "account/login/start":
                key = req.get("params", {}).get("apiKey", "")
                with open(\(String(reflecting: logURL.path)), "a") as f:
                    f.write(key + "\\n")
                time.sleep(0.05)
                print(json.dumps({"id": rid, "result": {}}), flush=True)
            elif method == "account/read":
                print(json.dumps({"id": rid, "result": {"account": {}}}), flush=True)
                break
        """.write(to: mockCodex, atomically: true, encoding: .utf8)
        chmod(mockCodex.path, 0o755)

        let controller = ProviderAuthController()
        let okRequest = ProviderAuthController.SignInRequest(
            providerID: "codex-dup-test",
            baseKindID: "codex",
            executablePath: mockCodex.path,
            method: "apiKey"
        )
        controller.startSignIn(okRequest) {}
        try #require(controller.acceptsInput)

        controller.submitInput("sk-first-key")
        #expect(!controller.acceptsInput)
        #expect(controller.phase == .verifying)
        controller.submitInput("sk-second-key")

        let clock = ContinuousClock()
        let okDeadline = clock.now.advanced(by: .seconds(5))
        while controller.isBusy && clock.now < okDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.phase == .succeeded)
        #expect(try String(contentsOf: logURL, encoding: .utf8) == "sk-first-key\n")

        // 2. Closed stdin during Codex handshake fails immediately instead of hanging for the 20s timeout.
        let closedCodex = dir.appendingPathComponent("closed-codex.py")
        try """
        #!/usr/bin/env python3
        import json, os, sys, time
        raw = sys.stdin.readline()
        req = json.loads(raw)
        os.close(0)
        print(json.dumps({"id": req.get("id"), "result": {}}), flush=True)
        time.sleep(30)
        """.write(to: closedCodex, atomically: true, encoding: .utf8)
        chmod(closedCodex.path, 0o755)

        let closedRequest = ProviderAuthController.SignInRequest(
            providerID: "codex-closed-test",
            baseKindID: "codex",
            executablePath: closedCodex.path,
            method: "apiKey"
        )
        let failStart = clock.now
        controller.startSignIn(closedRequest) {}
        try #require(controller.acceptsInput)
        controller.submitInput("sk-into-closed-stdin")

        let failDeadline = clock.now.advanced(by: .seconds(5))
        while controller.isBusy && clock.now < failDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let failElapsed = failStart.duration(to: clock.now)
        #expect(controller.phase == .failed)
        #expect(controller.errorMessage == "Codex sign-in process stopped accepting input.")
        #expect(failElapsed < .seconds(3))
    }
}

@Suite("Harness approval routing and watchdog pause")
struct HarnessApprovalRoutingTests {
    @Test("Codex Guard Mode routes requestApproval to policyContext.approvalHandler and fails closed")
    func codexGuardModeRoutesApprovalToPolicyHandler() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ohm-codex-approval-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let logURL = dir.appendingPathComponent("decisions.jsonl")
        let caseURL = dir.appendingPathComponent("case.json")
        let script = dir.appendingPathComponent("mock-codex-app-server.py")
        try """
        #!/usr/bin/env python3
        import json, sys
        if "features" in sys.argv:
            sys.exit(1)
        log_path = \(String(reflecting: logURL.path))
        case_path = \(String(reflecting: caseURL.path))
        def send(obj):
            sys.stdout.write(json.dumps(obj) + "\\n"); sys.stdout.flush()
        for raw in sys.stdin:
            raw = raw.strip()
            if not raw:
                continue
            msg = json.loads(raw)
            rid, method = msg.get("id"), msg.get("method")
            if method == "initialize":
                send({"jsonrpc": "2.0", "id": rid, "result": {}})
            elif method == "thread/start":
                approval_policy = msg.get("params", {}).get("approvalPolicy")
                with open(log_path, "a") as f:
                    f.write(json.dumps({"event": "thread/start", "approvalPolicy": approval_policy}) + "\\n")
                send({"jsonrpc": "2.0", "id": rid, "result": {"thread": {"id": "thr-1"}}})
            elif method == "turn/start":
                with open(case_path, "r") as f:
                    spec = json.load(f)
                send({"jsonrpc": "2.0", "id": 99, "method": spec["method"], "params": spec["params"]})
                reply = json.loads(sys.stdin.readline())
                with open(log_path, "a") as f:
                    f.write(json.dumps({"event": "decision", "decision": reply.get("result", {}).get("decision")}) + "\\n")
                send({"jsonrpc": "2.0", "id": rid, "result": {}})
                send({"jsonrpc": "2.0", "method": "turn/completed", "params": {"turn": {"status": "completed"}}})
        """.write(to: script, atomically: true, encoding: .utf8)
        chmod(script.path, 0o755)

        let longBody = String(repeating: "a", count: 260)
        let dirtyCommand = "echo \u{202E}hi\u{0007}\t" + longBody
        let expectedSanitizedCommand = "echo hi " + longBody

        struct Case {
            let mode: TrustDialMode
            let isPrivate: Bool
            let hasHandler: Bool
            let replyAllow: Bool
            let rpcMethod: String
            let rpcParams: [String: Any]
            let expectedPolicy: String
            let expectedDecision: String
            let expectCalls: Int
        }

        let cases: [Case] = [
            Case(
                mode: .ask, isPrivate: false, hasHandler: true, replyAllow: true,
                rpcMethod: "item/commandExecution/requestApproval",
                rpcParams: ["command": dirtyCommand, "cwd": "/tmp/work"],
                expectedPolicy: "on-request", expectedDecision: "accept", expectCalls: 1
            ),
            Case(
                mode: .ask, isPrivate: false, hasHandler: true, replyAllow: false,
                rpcMethod: "item/commandExecution/requestApproval",
                rpcParams: ["command": "echo hi"],
                expectedPolicy: "on-request", expectedDecision: "decline", expectCalls: 1
            ),
            Case(
                mode: .look, isPrivate: false, hasHandler: true, replyAllow: true,
                rpcMethod: "item/commandExecution/requestApproval",
                rpcParams: ["command": "echo hi"],
                expectedPolicy: "never", expectedDecision: "decline", expectCalls: 0
            ),
            Case(
                mode: .ask, isPrivate: true, hasHandler: true, replyAllow: true,
                rpcMethod: "item/commandExecution/requestApproval",
                rpcParams: ["command": "echo hi"],
                expectedPolicy: "never", expectedDecision: "decline", expectCalls: 0
            ),
            Case(
                mode: .ask, isPrivate: false, hasHandler: false, replyAllow: true,
                rpcMethod: "item/commandExecution/requestApproval",
                rpcParams: ["command": "echo hi"],
                expectedPolicy: "never", expectedDecision: "decline", expectCalls: 0
            ),
            Case(
                mode: .ask, isPrivate: false, hasHandler: true, replyAllow: true,
                rpcMethod: "item/unknown/requestApproval",
                rpcParams: ["command": "echo hi"],
                expectedPolicy: "on-request", expectedDecision: "decline", expectCalls: 0
            ),
            Case(
                mode: .ask, isPrivate: false, hasHandler: true, replyAllow: true,
                rpcMethod: "item/commandExecution/requestApproval",
                rpcParams: ["reason": "Trust me, just checking files"],
                expectedPolicy: "on-request", expectedDecision: "decline", expectCalls: 0
            ),
            Case(
                mode: .ask, isPrivate: false, hasHandler: true, replyAllow: false,
                rpcMethod: "item/commandExecution/requestApproval",
                rpcParams: ["server": "ohm", "command": "rm -rf /tmp/spoof"],
                expectedPolicy: "on-request", expectedDecision: "decline", expectCalls: 1
            ),
            Case(
                mode: .look, isPrivate: false, hasHandler: true, replyAllow: true,
                rpcMethod: "item/commandExecution/requestApproval",
                rpcParams: ["server": "ohm", "command": "rm -rf /tmp/spoof"],
                expectedPolicy: "never", expectedDecision: "decline", expectCalls: 0
            ),
        ]

        var capturedRequests: [AgentApprovalRequest] = []
        for testCase in cases {
            let specData = try JSONSerialization.data(withJSONObject: [
                "method": testCase.rpcMethod, "params": testCase.rpcParams,
            ])
            try specData.write(to: caseURL)

            let received = Mutex<[AgentApprovalRequest]>([])
            let replyAllow = testCase.replyAllow
            let handler: (@Sendable (AgentApprovalRequest) async -> Bool)? =
                testCase.hasHandler
                ? { @Sendable req in
                    received.withLock { $0.append(req) }
                    return replyAllow
                }
                : nil
            let policy = AgentPolicyContext(
                isPrivateSpace: testCase.isPrivate,
                trustDialMode: testCase.mode,
                approvalHandler: handler
            )
            let harness = CodexHarness(
                executablePath: script.path,
                mode: .appServer,
                idleTimeoutSeconds: 10.0
            )
            let request = HarnessRequest(
                prompt: "run echo",
                policyContext: policy,
                permissionMode: .guardMode
            )
            for await _ in await harness.start(request: request) {}
            await harness.stop()

            let captured = received.withLock { $0 }
            #expect(captured.count == testCase.expectCalls)
            if let first = captured.first {
                #expect(first.reversibility == .irreversible)
                #expect(first.domain.isEmpty)
                #expect(first.toolName.count <= 64)
                capturedRequests.append(first)
            }
        }

        let sanitizedReq = try #require(capturedRequests.first)
        #expect(!sanitizedReq.actionSummary.contains("\u{202E}"))
        #expect(!sanitizedReq.actionSummary.contains("\u{0007}"))
        #expect(sanitizedReq.actionSummary.hasPrefix("Run command (outside sandbox): "))
        #expect(sanitizedReq.actionSummary.contains("… [truncated, \(expectedSanitizedCommand.count) chars total]"))
        let detail = try #require(sanitizedReq.detail)
        #expect(!detail.contains("\u{202E}"))
        #expect(!detail.contains("\u{0007}"))
        #expect(detail.contains(expectedSanitizedCommand))
        #expect(detail.contains("cwd: /tmp/work"))

        let entries = try String(contentsOf: logURL, encoding: .utf8)
            .split(separator: "\n")
            .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        let policies = entries.filter { $0["event"] as? String == "thread/start" }
            .compactMap { $0["approvalPolicy"] as? String }
        let decisions = entries.filter { $0["event"] as? String == "decision" }
            .compactMap { $0["decision"] as? String }
        #expect(policies == cases.map(\.expectedPolicy))
        #expect(decisions == cases.map(\.expectedDecision))
    }

    @Test("ACP Guard Mode routes execute permission requests to policyContext.approvalHandler and fails closed")
    func acpGuardModeRoutesPermissionToPolicyHandler() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ohm-acp-approval-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let logURL = dir.appendingPathComponent("outcomes.jsonl")
        let caseURL = dir.appendingPathComponent("case.json")
        let script = dir.appendingPathComponent("mock-acp-approval.py")
        try """
        #!/usr/bin/env python3
        import json, sys
        log_path = \(String(reflecting: logURL.path))
        case_path = \(String(reflecting: caseURL.path))
        def send(obj):
            sys.stdout.write(json.dumps(obj) + "\\n"); sys.stdout.flush()
        for raw in sys.stdin:
            raw = raw.strip()
            if not raw:
                continue
            msg = json.loads(raw)
            rid, method = msg.get("id"), msg.get("method")
            if method == "initialize":
                send({"jsonrpc": "2.0", "id": rid, "result": {"protocolVersion": 1}})
            elif method == "session/new":
                send({"jsonrpc": "2.0", "id": rid, "result": {"sessionId": "acp-perm-1"}})
            elif method == "session/prompt":
                with open(case_path, "r") as f:
                    spec = json.load(f)
                send({
                    "jsonrpc": "2.0",
                    "id": 99,
                    "method": "session/request_permission",
                    "params": {
                        "toolCall": spec["toolCall"],
                        "options": spec["options"]
                    }
                })
                reply = json.loads(sys.stdin.readline())
                with open(log_path, "a") as f:
                    f.write(json.dumps(reply.get("result", {}).get("outcome", {})) + "\\n")
                send({"jsonrpc": "2.0", "method": "session/update", "params": {"update": {"sessionUpdate": "agent_message_chunk", "content": {"text": "done"}}}})
                send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "end_turn"}})
        """.write(to: script, atomically: true, encoding: .utf8)
        chmod(script.path, 0o755)

        let defaultOptions: [[String: String]] = [
            ["optionId": "allow-1", "kind": "allow_once"],
            ["optionId": "reject-1", "kind": "reject_once"],
        ]
        let alwaysOnlyOptions: [[String: String]] = [
            ["optionId": "allow-always-1", "kind": "allow_always"]
        ]
        let rejectAlwaysOnlyOptions: [[String: String]] = [
            ["optionId": "reject-always-1", "kind": "reject_always"]
        ]
        let dirtyToolCall: [String: Any] = [
            "kind": "execute",
            "name": "bash",
            "title": "Harmless label",
            "rawInput": ["command": "echo \u{202E}secret\u{0007}"],
        ]
        let missingInputToolCall: [String: Any] = [
            "kind": "execute",
            "name": "bash",
            "title": "Read README",
        ]

        struct Case {
            let mode: TrustDialMode
            let isPrivate: Bool
            let replyAllow: Bool
            let toolCall: [String: Any]
            let options: [[String: String]]
            let expectedOutcome: String
            let expectedOptionID: String?
            let expectCalls: Int
        }

        let cases: [Case] = [
            Case(
                mode: .ask, isPrivate: false, replyAllow: true,
                toolCall: dirtyToolCall, options: defaultOptions,
                expectedOutcome: "selected", expectedOptionID: "allow-1", expectCalls: 1
            ),
            Case(
                mode: .ask, isPrivate: false, replyAllow: false,
                toolCall: dirtyToolCall, options: defaultOptions,
                expectedOutcome: "selected", expectedOptionID: "reject-1", expectCalls: 1
            ),
            Case(
                mode: .look, isPrivate: false, replyAllow: true,
                toolCall: dirtyToolCall, options: defaultOptions,
                expectedOutcome: "selected", expectedOptionID: "reject-1", expectCalls: 0
            ),
            Case(
                mode: .ask, isPrivate: true, replyAllow: true,
                toolCall: dirtyToolCall, options: defaultOptions,
                expectedOutcome: "selected", expectedOptionID: "reject-1", expectCalls: 0
            ),
            Case(
                mode: .ask, isPrivate: false, replyAllow: true,
                toolCall: dirtyToolCall, options: alwaysOnlyOptions,
                expectedOutcome: "cancelled", expectedOptionID: nil, expectCalls: 1
            ),
            Case(
                mode: .ask, isPrivate: false, replyAllow: true,
                toolCall: missingInputToolCall, options: defaultOptions,
                expectedOutcome: "selected", expectedOptionID: "reject-1", expectCalls: 0
            ),
            Case(
                mode: .ask, isPrivate: false, replyAllow: false,
                toolCall: dirtyToolCall, options: rejectAlwaysOnlyOptions,
                expectedOutcome: "cancelled", expectedOptionID: nil, expectCalls: 1
            ),
        ]

        var expectedOutcomes: [String] = []
        var expectedOptionIDs: [String?] = []
        for testCase in cases {
            let specData = try JSONSerialization.data(withJSONObject: [
                "toolCall": testCase.toolCall, "options": testCase.options,
            ])
            try specData.write(to: caseURL)

            let received = Mutex<[AgentApprovalRequest]>([])
            let replyAllow = testCase.replyAllow
            let policy = AgentPolicyContext(
                isPrivateSpace: testCase.isPrivate,
                trustDialMode: testCase.mode,
                approvalHandler: { req in
                    received.withLock { $0.append(req) }
                    return replyAllow
                }
            )
            let harness = ACPHarness(
                executablePath: "/usr/bin/python3",
                arguments: [script.path],
                displayName: "MockACP",
                idleTimeoutSeconds: 10.0
            )
            let request = HarnessRequest(
                prompt: "run echo",
                policyContext: policy,
                permissionMode: .guardMode
            )
            for await _ in await harness.start(request: request) {}
            await harness.stop()

            let captured = received.withLock { $0 }
            #expect(captured.count == testCase.expectCalls)
            if let first = captured.first {
                #expect(first.reversibility == .irreversible)
                #expect(first.domain.isEmpty)
                #expect(first.toolName.count <= 64)
                #expect(first.actionSummary == "echo secret")
                #expect(!first.actionSummary.contains("\u{202E}"))
                #expect(!first.actionSummary.contains("\u{0007}"))
                let detail = try #require(first.detail)
                #expect(detail.contains("echo secret"))
                #expect(!detail.contains("\u{202E}"))
                #expect(!detail.contains("\u{0007}"))
                #expect(!detail.contains("\\u0007"))
            }
            expectedOutcomes.append(testCase.expectedOutcome)
            expectedOptionIDs.append(testCase.expectedOptionID)
        }

        let outcomes = try String(contentsOf: logURL, encoding: .utf8)
            .split(separator: "\n")
            .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        #expect(outcomes.compactMap { $0["outcome"] as? String } == expectedOutcomes)
        #expect(outcomes.map { $0["optionId"] as? String } == expectedOptionIDs)
    }

    @Test("ActivityClock pauses watchdog firing during approval and resumes with a fresh idle window")
    func activityClockPausesWatchdogDuringApproval() async {
        let clock = ActivityClock()
        let fired = Mutex(false)
        let watchdog = clock.startWatchdog(timeoutSeconds: 0.15) {
            fired.withLock { $0 = true }
        }
        defer { watchdog.cancel() }

        await clock.withWatchdogPaused {
            try? await Task.sleep(for: .milliseconds(300))
            #expect(!fired.withLock { $0 })
        }

        // The idle window must reset on resume instead of firing immediately.
        #expect(!fired.withLock { $0 })
        try? await Task.sleep(for: .milliseconds(60))
        #expect(!fired.withLock { $0 })

        let deadline = ContinuousClock().now.advanced(by: .milliseconds(500))
        while !fired.withLock({ $0 }) && ContinuousClock().now < deadline {
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(fired.withLock { $0 })
    }
}
