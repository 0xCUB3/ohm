import Foundation
import OhmAgentRuntime
import OhmCore
import XCTest

@testable import Ohm

@MainActor
final class OrbitProviderSettingsTests: XCTestCase {
    func testClaudePlanDetailUsesTheMostSpecificInformationAvailable() {
        for (tier, expected) in [
            ("max_5x", "Claude Max 5x"), ("default_claude_max_20x", "Claude Max 20x"),
            ("claude-max-5x", "Claude Max 5x"), ("ultra", "Claude Max"),
            ("default_claude_ai", "Claude Max"), ("default", "Claude Max"), ("ai", "Claude Max"),
            (" ", "Claude Max"), ("max", "Claude Max"),
        ] {
            let output = #"{"planTier":"\#(tier)","subscriptionType":"max","authMethod":"claude.ai"}"#
            XCTAssertEqual(HarnessDiscovery.parseAuthDetail(providerID: "claude", output: output), expected, tier)
        }
        for (output, expected) in [
            (#"{"planTier":"ultra"}"#, "Claude Ultra"),
            (#"{"planTier":"default_raven","subscriptionType":"team"}"#, "Claude Team"),
            (#"{"planTier":42,"subscriptionType":"max"}"#, "Claude Max"),
            (#"{"planTier":{},"authMethod":"sso"}"#, "sso"),
            (#"{"planTier":"default_claude_ai","authMethod":"sso"}"#, "sso"),
        ] {
            XCTAssertEqual(HarnessDiscovery.parseAuthDetail(providerID: "claude", output: output), expected, output)
        }
    }

    func testProviderEnableDisableAndVersionParsingPersistence() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-prov-mac-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        XCTAssertEqual(HarnessDiscovery.extractVersionString(from: "codex-cli 0.179.0"), "v0.179.0")
        XCTAssertEqual(HarnessDiscovery.extractVersionString(from: "2.1.353 (Claude Code)"), "v2.1.353")
        XCTAssertEqual(HarnessDiscovery.extractVersionString(from: "1.6.1"), "v1.6.1")
        XCTAssertEqual(
            HarnessDiscovery.parseAuthDetail(
                providerID: "claude",
                output: #"{"loggedIn":true,"subscriptionType":"max","authMethod":"claude.ai"}"#
            ),
            "Claude Max"
        )
        XCTAssertEqual(
            HarnessDiscovery.parseAuthDetail(providerID: "codex", output: "Logged in using ChatGPT\n"),
            "ChatGPT"
        )

        let storageURL = tempDir.appendingPathComponent("providers.json")
        let service = LocalProviderSettingsService(
            storageURL: storageURL,
            scanOverride: { customPaths, _ in
                HarnessDiscoveryReport(
                    loginShell: "/bin/zsh",
                    discoveryPATH: ["/usr/local/bin"],
                    harnesses: [
                        DiscoveredHarness(
                            name: "codex",
                            executablePath: customPaths["codex"] ?? "/usr/local/bin/codex",
                            authStatus: .authenticated,
                            providerID: "codex",
                            version: "v0.179.0",
                            authDetail: "ChatGPT",
                            listedModels: [
                                HarnessListedModel(
                                    id: "current", name: "Current", summary: "",
                                    efforts: ["low", "ultra", "persistent"], defaultEffort: "persistent")
                            ]
                        ),
                        DiscoveredHarness(
                            name: "claude",
                            executablePath: "/usr/local/bin/claude",
                            authStatus: .authenticated,
                            providerID: "claude",
                            version: "v2.1.353",
                            authDetail: "Claude Max"
                        ),
                    ]
                )
            }
        )

        let updated = service.apply(
            RemoteProviderSettingsPatch(
                providerID: "claude",
                isEnabled: false,
                defaultModelID: "claude-opus-5-5",
                defaultEffortID: "high",
                customBinaryPath: "/opt/bin/claude"
            )
        )
        let model = try XCTUnwrap(updated.providers.first { $0.id == "codex" }?.startingModel)
        XCTAssertEqual(model.efforts.map(\.id), ["low", "ultra", "persistent"])
        XCTAssertEqual(model.defaultEffortID, "persistent")
        let claude = try XCTUnwrap(updated.providers.first(where: { $0.id == "claude" }))
        XCTAssertFalse(claude.isEnabled)
        XCTAssertEqual(claude.compactStatusLine, "Disabled")
        XCTAssertEqual(claude.defaultModelID, "claude-opus-5-5")
        XCTAssertEqual(claude.defaultEffortID, "high")
        XCTAssertEqual(claude.customBinaryPath, "/opt/bin/claude")

        let persisted = LocalProviderSettingsService(storageURL: storageURL).loadConfig()
        XCTAssertEqual(persisted.providers["claude"]?.isEnabled, false)
        XCTAssertEqual(persisted.providers["claude"]?.defaultModelID, "claude-opus-5-5")
        XCTAssertEqual(persisted.providers["claude"]?.customBinaryPath, "/opt/bin/claude")

        // Minimal list hides uninstalled catalog providers until explicitly added via `+ Add provider`.
        XCTAssertEqual(updated.providers.map(\.id), ["codex", "claude"])
        XCTAssertEqual(updated.catalog.count, 10)

        // Adding a Custom ACP instance resolves to ACPHarness with user args and can be removed cleanly.
        let addedCustom = service.apply(
            RemoteProviderSettingsPatch(
                displayNameOverride: "Local ACP",
                customBinaryPath: "/bin/sh",
                customArguments: ["acp"],
                addProviderKindID: "custom"
            )
        )
        let customStatus = try XCTUnwrap(addedCustom.providers.first(where: { $0.baseKindID == "custom" }))
        XCTAssertEqual(customStatus.title, "Local ACP")
        XCTAssertTrue(customStatus.isRemovable)
        let customHarness = try XCTUnwrap(service.enabledHarnesses().first(where: { $0.providerID == customStatus.id }))
        XCTAssertEqual(customHarness.harnessKind, .acp)
        XCTAssertEqual(customHarness.acpArguments, ["acp"])

        let agyHarness = DiscoveredHarness(
            name: "agy", executablePath: "/Users/test/.local/bin/agy", authStatus: .unknown, providerID: "antigravity")
        XCTAssertEqual(agyHarness.acpArguments, ["acp"])
    }

    func testAllMacsSettingsFanOutAppliesLocallyAndGracefullyReportsOfflineMacs() async throws {
        let studioID = UUID()
        let airID = UUID()
        let patch = RemoteProviderSettingsPatch(providerID: "codex", isEnabled: false)

        let recorded = FanOutRecorder()
        let outcome = await ProviderSettingsCoordinator.apply(
            patch,
            scope: .allMacs,
            linkedMacs: [(id: studioID, name: "Mac Studio"), (id: airID, name: "MacBook Air")],
            applyLocal: { applied in
                await recorded.recordLocal(applied)
                return RemoteProviderSettingsSnapshot(
                    defaultProviderID: "claude",
                    providers: [
                        RemoteProviderStatus(
                            id: "codex", title: "Codex", symbol: "terminal", isInstalled: true, isEnabled: false)
                    ]
                )
            },
            applyRemote: { macID, applied in
                if macID == airID {
                    throw URLError(.cannotConnectToHost)
                }
                await recorded.recordRemote(macID, applied)
                return RemoteProviderSettingsSnapshot(defaultProviderID: "claude", providers: [])
            }
        )

        let localApplied = await recorded.localPatches
        let remoteApplied = await recorded.remotePatches
        XCTAssertEqual(localApplied, [patch])
        XCTAssertEqual(remoteApplied[studioID], [patch])
        XCTAssertNil(remoteApplied[airID])
        XCTAssertEqual(outcome.updatedRemoteIDs, [studioID])
        XCTAssertEqual(outcome.failedRemoteNames, ["MacBook Air"])
        XCTAssertEqual(outcome.primarySnapshot?.providers.first?.isEnabled, false)
        XCTAssertTrue(outcome.warningMessage?.contains("MacBook Air") == true)
    }

    /// An account, key or path never leaves the Mac it was typed on, even with All Macs chosen.
    func testAllMacsKeepsCredentialsOnThisMacAndTellsARefusalFromSilence() async throws {
        let macs = [(id: UUID(), name: "Mac Studio"), (id: UUID(), name: "MacBook Air")]
        let recorded = FanOutRecorder()
        func apply(_ patch: RemoteProviderSettingsPatch) async -> ProviderSettingsApplyOutcome {
            await ProviderSettingsCoordinator.apply(
                patch, scope: .allMacs, linkedMacs: macs,
                applyLocal: { applied in
                    await recorded.recordLocal(applied)
                    return RemoteProviderSettingsSnapshot()
                },
                applyRemote: { macID, applied in
                    await recorded.recordRemote(macID, applied)
                    if macID == macs[0].id { throw ProviderSettingsCoordinator.Refused() }
                    throw URLError(.timedOut)
                })
        }
        for secret in [
            RemoteProviderSettingsPatch(providerID: "antigravity", apiKey: "sk-secret"),
            RemoteProviderSettingsPatch(providerID: "codex", homePath: "/Users/me/.codex"),
        ] {
            let outcome = await apply(secret)
            XCTAssertNil(outcome.warningMessage)
        }
        var remote = await recorded.remotePatches
        XCTAssertTrue(remote.isEmpty)

        let outcome = await apply(RemoteProviderSettingsPatch(trustDial: .handsFree))
        remote = await recorded.remotePatches
        XCTAssertEqual(remote.count, 2)
        XCTAssertEqual(outcome.refusedRemoteNames, ["Mac Studio"])
        XCTAssertEqual(outcome.failedRemoteNames, ["MacBook Air"])

        do {
            _ = try await OhmDeviceLinkBridge().updateProviderSettings(
                on: UUID(), patch: RemoteProviderSettingsPatch(providerID: "codex", apiKey: "sk-secret"))
            XCTFail("A key was sent")
        } catch OhmDeviceLinkBridge.Failure.staysOnItsMac {
        }
    }

    func testBackwardCompatibleDecodingAndAPIKeyNeverLeakedInStatus() throws {
        // Legacy JSON payloads without new auth fields decode cleanly.
        let legacyConfigJSON = #"{"isEnabled":true,"baseKindID":"codex"}"#.data(using: .utf8)!
        let decodedConfig = try JSONDecoder().decode(ProviderUserConfig.self, from: legacyConfigJSON)
        XCTAssertNil(decodedConfig.authMethod)
        XCTAssertNil(decodedConfig.homePath)
        XCTAssertNil(decodedConfig.gcpProject)
        XCTAssertNil(decodedConfig.gcpLocation)
        XCTAssertNil(decodedConfig.apiKey)

        let legacyStatusJSON = """
            {"id":"antigravity","title":"Antigravity","symbol":"atom","isInstalled":true,"isEnabled":true}
            """.data(using: .utf8)!
        let decodedStatus = try JSONDecoder().decode(RemoteProviderStatus.self, from: legacyStatusJSON)
        XCTAssertEqual(decodedStatus.hasAPIKey, false)
        XCTAssertEqual(decodedStatus.compactStatusLine, "Installed · Sign-in not checked")

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ohm-prov-auth-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let storageURL = tempDir.appendingPathComponent("providers.json")
        let agyBase = tempDir.appendingPathComponent("agy-base", isDirectory: true)
        let fakeHome = tempDir.appendingPathComponent("fake-home", isDirectory: true)
        let service = LocalProviderSettingsService(
            storageURL: storageURL,
            antigravityBaseDirectory: agyBase,
            userHomeDirectory: fakeHome,
            scanOverride: { _, _ in
                HarnessDiscoveryReport(
                    loginShell: "/bin/zsh",
                    discoveryPATH: ["/usr/local/bin"],
                    harnesses: [
                        DiscoveredHarness(
                            name: "agy",
                            executablePath: "/usr/local/bin/agy",
                            authStatus: .unknown,
                            providerID: "antigravity"
                        ),
                        DiscoveredHarness(
                            name: "codex",
                            executablePath: "/usr/local/bin/codex",
                            authStatus: .authenticated,
                            providerID: "codex"
                        ),
                    ]
                )
            }
        )

        let secret = "sk-test-secret-never-echo-12345"
        let updated = service.apply(
            RemoteProviderSettingsPatch(
                providerID: "antigravity",
                authMethod: "gemini-api-key",
                gcpProject: "my-proj",
                gcpLocation: "us-central1",
                apiKey: secret
            )
        )
        let agyStatus = try XCTUnwrap(updated.providers.first(where: { $0.id == "antigravity" }))
        XCTAssertTrue(agyStatus.hasAPIKey)
        XCTAssertEqual(agyStatus.authMethod, "gemini-api-key")
        XCTAssertEqual(agyStatus.gcpProject, "my-proj")
        XCTAssertEqual(agyStatus.gcpLocation, "us-central1")
        XCTAssertEqual(agyStatus.authStatus, "configured")
        XCTAssertEqual(agyStatus.authDetail, "API key")
        XCTAssertEqual(agyStatus.compactStatusLine, "Configured · API key")
        XCTAssertTrue(agyStatus.isReadyToRun)

        let encodedStatus = String(decoding: try JSONEncoder().encode(agyStatus), as: UTF8.self)
        XCTAssertFalse(encodedStatus.contains(secret))

        // settings.json never stores API keys.
        let profileDir = AntigravityProfileSupport.profileDirectory(for: "antigravity", baseDirectory: agyBase)
        let settingsText = try String(contentsOf: AntigravityProfileSupport.settingsFileURL(for: profileDir))
        XCTAssertTrue(settingsText.contains("gemini-api-key"))
        XCTAssertTrue(settingsText.contains("my-proj"))
        XCTAssertFalse(settingsText.contains(secret))

        // providers.json is saved owner-only (0600).
        let attrs = try FileManager.default.attributesOfItem(atPath: storageURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(perms, 0o600)

        // Codex homePath persists cleanly and clears on reset.
        let withHome = service.apply(RemoteProviderSettingsPatch(providerID: "codex", homePath: "~/.codex-work"))
        XCTAssertEqual(withHome.providers.first(where: { $0.id == "codex" })?.homePath, "~/.codex-work")

        let reset = service.apply(RemoteProviderSettingsPatch(providerID: "antigravity", resetProvider: true))
        let agyAfterReset = try XCTUnwrap(reset.providers.first(where: { $0.id == "antigravity" }))
        XCTAssertFalse(agyAfterReset.hasAPIKey)
        XCTAssertNil(agyAfterReset.gcpProject)
        XCTAssertEqual(agyAfterReset.authMethod, "oauth-personal")

        // Clearing an API key directly (used by Antigravity Sign out / Remove key) clears hasAPIKey.
        _ = service.apply(
            RemoteProviderSettingsPatch(
                providerID: "antigravity",
                authMethod: "gemini-api-key",
                apiKey: secret
            )
        )
        let clearedKey = service.apply(RemoteProviderSettingsPatch(providerID: "antigravity", apiKey: ""))
        let agyAfterClear = try XCTUnwrap(clearedKey.providers.first(where: { $0.id == "antigravity" }))
        XCTAssertFalse(agyAfterClear.hasAPIKey)
        XCTAssertEqual(agyAfterClear.authStatus, "unauthenticated")
    }

    func testSnapshotIsReadOnlyAndApplyPreparesAntigravityProfile() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ohm-prov-ro-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let storageURL = tempDir.appendingPathComponent("providers.json")
        let agyBase = tempDir.appendingPathComponent("agy-base", isDirectory: true)
        let fakeHome = tempDir.appendingPathComponent("fake-home", isDirectory: true)
        let globalToken = AntigravityProfileSupport.globalTokenFileURL(userHomeDirectory: fakeHome)
        try FileManager.default.createDirectory(
            at: globalToken.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("token-bytes".utf8).write(to: globalToken)

        let service = LocalProviderSettingsService(
            storageURL: storageURL,
            antigravityBaseDirectory: agyBase,
            userHomeDirectory: fakeHome,
            scanOverride: { _, _ in
                HarnessDiscoveryReport(
                    loginShell: "/bin/zsh",
                    discoveryPATH: ["/usr/local/bin"],
                    harnesses: [
                        DiscoveredHarness(
                            name: "agy",
                            executablePath: "/usr/local/bin/agy",
                            authStatus: .unknown,
                            providerID: "antigravity"
                        )
                    ]
                )
            }
        )

        let profileDir = AntigravityProfileSupport.profileDirectory(for: "antigravity", baseDirectory: agyBase)
        let settingsURL = AntigravityProfileSupport.settingsFileURL(for: profileDir)
        let localTokenURL = AntigravityProfileSupport.tokenFileURL(for: profileDir)

        // Read-only snapshot() must not create profile directories, settings.json, or copy tokens.
        _ = service.snapshot()
        XCTAssertFalse(FileManager.default.fileExists(atPath: profileDir.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: settingsURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: localTokenURL.path))

        // apply() prepares the Antigravity profile directory and settings.json.
        _ = service.apply(
            RemoteProviderSettingsPatch(
                providerID: "antigravity",
                authMethod: "oauth-personal"
            )
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: settingsURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: localTokenURL.path))
        let harness = try XCTUnwrap(service.enabledHarnesses().first(where: { $0.id == "antigravity" }))
        XCTAssertEqual(harness.profileDirectoryPath, profileDir.path)
    }

    func testAntigravityProfileArgsEnvTokenSeedingAndAuthURLParsing() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-agy-prof-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let agyBase = tempDir.appendingPathComponent("base", isDirectory: true)
        let fakeHome = tempDir.appendingPathComponent("home", isDirectory: true)
        let globalToken = AntigravityProfileSupport.globalTokenFileURL(userHomeDirectory: fakeHome)
        try FileManager.default.createDirectory(
            at: globalToken.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("token-bytes".utf8).write(to: globalToken)

        let profileDir = AntigravityProfileSupport.prepareProfile(
            instanceID: "antigravity",
            authMethod: "oauth-personal",
            baseDirectory: agyBase,
            userHomeDirectory: fakeHome
        )
        let localToken = AntigravityProfileSupport.tokenFileURL(for: profileDir)
        XCTAssertTrue(FileManager.default.fileExists(atPath: localToken.path))
        let tokenAttrs = try FileManager.default.attributesOfItem(atPath: localToken.path)
        XCTAssertEqual((tokenAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        let args = AntigravityProfileSupport.arguments(profileDir: profileDir)
        XCTAssertEqual(args, ["acp", "--gemini-dir", profileDir.path, "--app-data-dir", "antigravity-acp"])

        let env = AntigravityProfileSupport.environment(profileDir: profileDir, authMethod: "oauth-personal")
        XCTAssertEqual(env["GEMINI_HOME"], profileDir.path)
        XCTAssertEqual(env["AGY_ACP_FORCE_FILE_STORAGE"], "1")
        XCTAssertEqual(env["AGY_CLI_FORCE_FILE_TOKEN_STORAGE"], "1")
        XCTAssertEqual(env["AGY_CLI_DISABLE_AUTO_UPDATE"], "true")

        // Signing out removes the token and prevents silent re-seeding on the next prepareProfile.
        try AntigravityProfileSupport.markSignedOut(profileDir: profileDir)
        XCTAssertFalse(FileManager.default.fileExists(atPath: localToken.path))
        _ = AntigravityProfileSupport.prepareProfile(
            instanceID: "antigravity",
            authMethod: "oauth-personal",
            baseDirectory: agyBase,
            userHomeDirectory: fakeHome
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: localToken.path))

        // URL and callback code extraction helpers.
        let googleLine =
            "\u{001b}[32mOpen: https://accounts.google.com/o/oauth2/auth?client_id=abc&state=xyz.\u{001b}[0m"
        XCTAssertEqual(
            ProviderAuthController.extractGoogleAuthURL(from: googleLine)?.absoluteString,
            "https://accounts.google.com/o/oauth2/auth?client_id=abc&state=xyz"
        )
        XCTAssertEqual(
            ProviderAuthController.extractAntigravityLoginCode(
                from: "https://antigravity.google/oauth-callback?state=xyz&code=4%2Fcode123"
            ),
            "4/code123"
        )
        XCTAssertEqual(ProviderAuthController.extractAntigravityLoginCode(from: "bare-code-99"), "bare-code-99")
        XCTAssertEqual(
            ProviderAuthController.extractClaudeAuthURL(
                from: "Visit https://claude.ai/oauth/authorize?state=s1 to sign in."
            )?.absoluteString,
            "https://claude.ai/oauth/authorize?state=s1"
        )
    }
}

private actor FanOutRecorder {
    var localPatches: [RemoteProviderSettingsPatch] = []
    var remotePatches: [UUID: [RemoteProviderSettingsPatch]] = [:]

    func recordLocal(_ patch: RemoteProviderSettingsPatch) {
        localPatches.append(patch)
    }

    func recordRemote(_ id: UUID, _ patch: RemoteProviderSettingsPatch) {
        remotePatches[id, default: []].append(patch)
    }
}
