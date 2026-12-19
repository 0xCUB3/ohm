import Foundation
import OhmAgentRuntime
import OhmCore
import XCTest

@testable import Ohm

@MainActor
final class OrbitProviderSettingsTests: XCTestCase {
    func testMachineScopeBarHiddenWhenZeroLinkedMacsAndShownWhenAtLeastOne() {
        XCTAssertFalse(ProviderSettingsScope.showsScopeBar(linkedMacCount: 0))
        XCTAssertTrue(ProviderSettingsScope.showsScopeBar(linkedMacCount: 1))
        XCTAssertTrue(ProviderSettingsScope.showsScopeBar(linkedMacCount: 3))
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
                            authDetail: "ChatGPT"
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
