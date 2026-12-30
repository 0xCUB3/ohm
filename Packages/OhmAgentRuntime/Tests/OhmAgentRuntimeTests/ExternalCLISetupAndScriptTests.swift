import CryptoKit
import Darwin
import Foundation
import OhmCore
import OhmMemory
import Synchronization
import Testing

@testable import OhmAgentRuntime

/// A browser whose background tabs stay open until closed, and which records what reaches other apps.
private actor ScriptBridge: StubOhmBrowserBridge {
    nonisolated let visible = AgentTabSummary(
        id: UUID(), title: "Mail", urlString: "https://mail.example.com/", isActive: true)
    private(set) var opened: [AgentTabSummary] = []
    private(set) var closed: [UUID] = []
    private(set) var settled: [UUID] = []
    private(set) var acts: [(tabID: UUID, ref: String, clearFirst: Bool)] = []
    private(set) var computerCalls: [(action: String, arguments: [String: JSONValue])] = []
    /// Without the looks that follow an action.
    var computerActions: [String] { computerCalls.map(\.action).filter { $0 != "tree" } }
    private let openDelay: Duration
    private let computerReply: String
    private var onComputer: (@Sendable (String) async throws -> Void)?

    init(openDelay: Duration = .zero, computerReply: String = #"{"ok":true}"#) {
        self.openDelay = openDelay
        self.computerReply = computerReply
    }

    var leaked: Int { opened.filter { !closed.contains($0.id) }.count }

    /// Polls for a cleanup that finishes after `evaluate` has reported its timeout.
    func waitUntilClosed(_ count: Int) async -> Bool {
        for _ in 0..<200 where closed.count < count { try? await Task.sleep(for: .milliseconds(10)) }
        return closed.count == count && leaked == 0
    }

    func listTabs(includePrivate: Bool) async -> [AgentTabSummary] {
        [visible] + opened.filter { !closed.contains($0.id) }
    }
    func activeTabID() async -> UUID? { visible.id }
    func openTab(url: URL, background: Bool) async throws -> AgentTabSummary {
        try? await Task.sleep(for: openDelay)
        if url.host == "down.example.com" { throw BrowserBridgeError.navigationFailed(url.absoluteString) }
        let tab = AgentTabSummary(
            id: UUID(), title: url.host ?? "", urlString: url.absoluteString, isBackground: background)
        opened.append(tab)
        return tab
    }
    func closeTab(id: UUID) async -> Bool {
        closed.append(id)
        return true
    }
    func waitForNavigationSettle(tabID: UUID, timeoutMs: Int) async { settled.append(tabID) }
    func focusTab(id: UUID) async -> Bool { true }
    func snapshot(tabID: UUID, interactiveOnly: Bool, showHidden: Bool, selector: String?) async throws
        -> AgentSnapshotResult
    {
        AgentSnapshotResult(tree: "", diff: "", generation: 1, url: "", title: "", refsCount: 0)
    }
    func readPage(tabID: UUID) async throws -> AgentPageReadResult {
        AgentPageReadResult(title: "", url: "", paragraphs: ["One", "Two"], links: [])
    }
    func act(tabID: UUID, ref: String, action: String, text: String?) async throws -> AgentActResult {
        AgentActResult(ok: true, ref: ref, action: action)
    }
    func act(tabID: UUID, ref: String, action: String, text: String?, clearFirst: Bool) async throws -> AgentActResult {
        acts.append((tabID, ref, clearFirst))
        return AgentActResult(ok: true, ref: ref, action: action)
    }
    func evaluateReadOnly(tabID: UUID, expression: String) async throws -> String {
        ([visible] + opened).first { $0.id == tabID }?.title ?? ""
    }
    func computerAction(action: String, arguments: [String: JSONValue]) async throws -> String {
        computerCalls.append((action, arguments))
        try await onComputer?(action)
        return computerReply
    }
    func setOnComputer(_ action: @escaping @Sendable (String) async throws -> Void) { onComputer = action }
}

private func temporaryHome() throws -> URL {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(
        "ohm-home-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    return home
}

private func sha256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

// MARK: - CLI Link and Agent Skill

@Suite("CLI link and agent skill installer")
struct ExternalCLISetupAndScriptTests {
    private func states(_ statuses: [ManagedSkillTargetStatus]) -> [String: ManagedSkillTargetStatus.State] {
        Dictionary(uniqueKeysWithValues: statuses.map { ($0.id, $0.state) })
    }

    @Test("The CLI link replaces and removes only Ohm's own links")
    func foreignSymlinkIsKept() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let fm = FileManager.default
        let setup = ExternalAgentSetup(homeDirectory: home, searchPaths: [])
        let link = home.appendingPathComponent(".local/bin/ohm").path
        let bundled = home.appendingPathComponent("Ohm.app/Contents/Helpers/ohm").path
        try fm.createDirectory(
            atPath: home.appendingPathComponent(".local/bin").path, withIntermediateDirectories: true)

        // A resistor calculator called `ohm`, and another vendor's app whose name only starts like Ohm's.
        let impostor = home.appendingPathComponent("Ohm9.app/Contents")
        try fm.createDirectory(at: impostor, withIntermediateDirectories: true)
        try (["CFBundleIdentifier": "com.example.ohm9"] as NSDictionary).write(
            to: impostor.appendingPathComponent("Info.plist"))
        for foreign in [
            "/opt/tools/ohm", "/Applications/OhmForce.app/Contents/MacOS/ohm", impostor.path + "/Helpers/ohm",
        ] {
            try fm.createSymbolicLink(atPath: link, withDestinationPath: foreign)
            #expect(setup.cliSymlinkStatus(expectedTarget: bundled) == .foreign(foreign))
            #expect(throws: ExternalAgentSetupError.pathOccupied(link)) { try setup.installCLISymlink(from: bundled) }
            #expect(try !setup.removeCLISymlink(from: bundled))
            #expect(try fm.destinationOfSymbolicLink(atPath: link) == foreign)
            try fm.removeItem(atPath: link)
        }

        try Data("mine".utf8).write(to: URL(fileURLWithPath: link))
        #expect(try !setup.removeCLISymlink(from: bundled))
        #expect(try String(contentsOfFile: link, encoding: .utf8) == "mine")
        try fm.removeItem(atPath: link)

        try fm.createSymbolicLink(atPath: link, withDestinationPath: "/Volumes/Old/Ohm.app/Contents/Helpers/ohm")
        #expect(
            setup.cliSymlinkHealth(expectedTarget: bundled)
                == .linkedElsewhere(target: "/Volumes/Old/Ohm.app/Contents/Helpers/ohm", isBroken: true))
        #expect(
            setup.cliSymlinkStatus(expectedTarget: bundled)
                == .linkedElsewhere("/Volumes/Old/Ohm.app/Contents/Helpers/ohm"))
        #expect(try setup.installCLISymlink(from: bundled) == .linked)
        #expect(try fm.contentsOfDirectory(atPath: home.appendingPathComponent(".local/bin").path) == ["ohm"])
        #expect(try setup.removeCLISymlink(from: bundled))
        #expect(setup.cliSymlinkStatus(expectedTarget: bundled) == .missing)

        // Distinguish a live alternate Ohm link from a broken one.
        let other = home.appendingPathComponent("Ohm-2.app/Contents/Helpers/ohm")
        try fm.createDirectory(at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: other)
        try fm.createSymbolicLink(atPath: link, withDestinationPath: other.path)
        #expect(
            setup.cliSymlinkHealth(expectedTarget: bundled)
                == .linkedElsewhere(target: other.path, isBroken: false))
        try fm.removeItem(atPath: link)
    }

    @Test("The skill installs and updates Ohm's copy, and never touches an edited or deleted one")
    func skillLifecycle() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let agents: Set<ExternalAgentClient> = [.claude, .codex]
        func install() throws -> [String: ManagedSkillTargetStatus.State] {
            states(try ExternalAgentSetup.installSkillsAuto(homeDirectory: home, detectedAgents: agents))
        }
        let claude = home.appendingPathComponent(".claude/skills/ohm/SKILL.md")
        let codex = home.appendingPathComponent(".codex/skills/ohm/SKILL.md")
        let shared = home.appendingPathComponent(".agents/skills/ohm/SKILL.md")
        let manifest = home.appendingPathComponent("Library/Application Support/Ohm/cli-skills-manifest.json")

        #expect(
            try install() == [
                "agents": .installed, "claude": .installed, "codex": .installed, "antigravity": .agentNotDetected,
                "cursor": .agentNotDetected, "opencode": .agentNotDetected, "pi": .agentNotDetected,
            ])
        #expect(FileManager.default.fileExists(atPath: shared.path))
        let skill = try String(contentsOf: claude, encoding: .utf8)
        #expect(skill.hasPrefix("---\nname: ohm\ndescription: "))
        let descriptionLine = try #require(skill.components(separatedBy: "\n").first { $0.hasPrefix("description: ") })
        #expect(descriptionLine.dropFirst("description: ".count).count < 300)
        #expect(!skill.contains("ohm-chart") && !skill.contains("ohm-visual"))
        #expect(
            skill.contains("browser_snapshot") && skill.contains("tool_search") && skill.contains("tool_call")
                && !skill.contains("delegate_task")
                && skill.contains("ohm browse script") && skill.contains("ohm snapshot"))
        #expect(skill.utf8.count < 850)

        // An older copy Ohm wrote: its recorded digest matches the file, but not today's skill.
        let older = Data("older skill".utf8)
        try older.write(to: claude)
        let record = try String(contentsOf: manifest, encoding: .utf8)
        let digest = sha256(older)
        let current = sha256(Data(skill.utf8))
        try record.replacingOccurrences(of: current, with: digest).write(
            to: manifest, atomically: true, encoding: .utf8)
        let before = ExternalAgentSetup.skillsStatus(homeDirectory: home, detectedAgents: agents)
        #expect(states(before)["claude"] == .stale && states(before)["claude"]?.isOutdated == true)
        // Launch refreshes the managed skill even with a current absolute link and leaves custom commands alone.
        let setup = ExternalAgentSetup(homeDirectory: home, searchPaths: [])
        let binary = home.appendingPathComponent("Ohm.app/Contents/Helpers/ohm").path
        let link = home.appendingPathComponent(".local/bin/ohm").path
        try setup.install(client: .claude, binaryPath: link)
        try setup.install(client: .codex, binaryPath: "/custom/wrapper")
        func refresh() {
            _ = setup.refreshConnections(bundledBinaryPath: binary, known: nil)
        }
        refresh()
        #expect(try String(contentsOf: claude, encoding: .utf8) == skill)
        #expect(setup.status(for: .claude).isCurrent(binaryPath: link))
        #expect(setup.status(for: .codex).isCurrent(binaryPath: "/custom/wrapper"))

        try Data("my own notes".utf8).write(to: claude)
        try FileManager.default.removeItem(at: codex)
        let old = "/Old/Ohm.app/Contents/Helpers/ohm"
        try setup.install(client: .codex, binaryPath: old)
        let config = try setup.configURL(for: .codex, scope: .user)
        let original = try String(contentsOf: config, encoding: .utf8)
        let edited = original + "enabled = false\n"
        try edited.write(to: config, atomically: true, encoding: .utf8)
        refresh()
        #expect(try String(contentsOf: config, encoding: .utf8) == edited)
        try original.write(to: config, atomically: true, encoding: .utf8)
        refresh()
        #expect(setup.status(for: .codex).isCurrent(binaryPath: link))
        #expect(
            try install() == [
                "agents": .installed, "claude": .edited, "codex": .removedByUser, "antigravity": .agentNotDetected,
                "cursor": .agentNotDetected, "opencode": .agentNotDetected, "pi": .agentNotDetected,
            ])
        #expect(
            try install() == [
                "agents": .installed, "claude": .edited, "codex": .removedByUser, "antigravity": .agentNotDetected,
                "cursor": .agentNotDetected, "opencode": .agentNotDetected, "pi": .agentNotDetected,
            ])
        #expect(try String(contentsOf: claude, encoding: .utf8) == "my own notes")
        #expect(!FileManager.default.fileExists(atPath: codex.path))

        // Uninstalling skills removes Ohm-owned files and never deletes edited or foreign files.
        let afterUninstall = states(try ExternalAgentSetup.uninstallSkills(homeDirectory: home))
        #expect(afterUninstall["claude"] == .edited)
        #expect(try String(contentsOf: claude, encoding: .utf8) == "my own notes")
        #expect(!FileManager.default.fileExists(atPath: shared.path))

        // Without a readable record, a deleted copy can't be told from a new one, so nothing is written.
        try Data("{".utf8).write(to: manifest)
        #expect(throws: ExternalAgentSetupError.self) { try install() }
        #expect(!FileManager.default.fileExists(atPath: codex.path))
    }

    @Test("Refreshing a connection keeps uninstalled skills absent even when the CLI path changes")
    func refreshAfterUninstall() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let setup = ExternalAgentSetup(homeDirectory: home, searchPaths: [])
        let binary = home.appendingPathComponent("Ohm.app/Contents/Helpers/ohm").path
        let installed = try setup.connect(target: .client(.codex), bundledBinaryPath: binary)
        #expect(states(installed.skills)["codex"] == .installed)
        try ExternalAgentSetup.uninstallSkills(homeDirectory: home)

        for path in [installed.binaryPath, "/Old/Ohm.app/Contents/Helpers/ohm"] {
            try setup.install(client: .codex, binaryPath: path)
            _ = setup.refreshConnections(bundledBinaryPath: binary, known: nil)
            #expect(setup.status(for: .codex).isCurrent(binaryPath: installed.binaryPath))
            let after = states(ExternalAgentSetup.skillsStatus(homeDirectory: home, detectedAgents: [.codex]))
            #expect(after["codex"] == .notInstalled && after["agents"] == .notInstalled)
        }
    }

    @Test("A custom MCP wrapper does not opt the person into installing skills")
    func refreshCustomWrapper() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let setup = ExternalAgentSetup(homeDirectory: home, searchPaths: [])
        try setup.install(client: .codex, binaryPath: "/custom/wrapper")
        let binary = home.appendingPathComponent("Ohm.app/Contents/Helpers/ohm").path
        _ = setup.refreshConnections(bundledBinaryPath: binary, known: nil)
        #expect(setup.status(for: .codex).isCurrent(binaryPath: "/custom/wrapper"))
        let after = states(ExternalAgentSetup.skillsStatus(homeDirectory: home, detectedAgents: [.codex]))
        #expect(after["codex"] == .notInstalled && after["agents"] == .notInstalled)
    }

    @Test("The person's own skill folders and symlinks are reported as foreign and left alone")
    func foreignSkillFolders() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let fm = FileManager.default
        let own = home.appendingPathComponent(".claude/skills/ohm")
        try fm.createDirectory(at: own, withIntermediateDirectories: true)
        try Data("notes".utf8).write(to: own.appendingPathComponent("notes.md"))
        // A skills folder kept in a dotfiles repository.
        let dotfiles = home.appendingPathComponent("dotfiles/skills")
        try fm.createDirectory(at: dotfiles, withIntermediateDirectories: true)
        try fm.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: home.appendingPathComponent(".codex/skills"), withDestinationURL: dotfiles)

        let result = try ExternalAgentSetup.installSkillsAuto(homeDirectory: home, detectedAgents: [.claude, .codex])
        #expect(
            states(result) == [
                "agents": .installed, "claude": .foreign, "codex": .foreign, "antigravity": .agentNotDetected,
                "cursor": .agentNotDetected, "opencode": .agentNotDetected, "pi": .agentNotDetected,
            ])
        #expect(try fm.contentsOfDirectory(atPath: own.path) == ["notes.md"])
        #expect(try fm.contentsOfDirectory(atPath: dotfiles.path).isEmpty)

        // Foreign skill files survive uninstallSkills untouched.
        _ = try ExternalAgentSetup.uninstallSkills(homeDirectory: home)
        #expect(try fm.contentsOfDirectory(atPath: own.path) == ["notes.md"])
    }

    @Test("skillsStatus writes nothing and skips agents that aren't installed")
    func statusIsReadOnly() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let statuses = ExternalAgentSetup.skillsStatus(homeDirectory: home, detectedAgents: [.claude])
        #expect(
            states(statuses) == [
                "agents": .notInstalled, "claude": .notInstalled, "codex": .agentNotDetected,
                "antigravity": .agentNotDetected, "cursor": .agentNotDetected, "opencode": .agentNotDetected,
                "pi": .agentNotDetected,
            ])
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.path).isEmpty)
    }

    @Test("Antigravity skill detects via .gemini/config or agy provider ID and installs under .gemini/config/skills")
    func antigravitySkillDetectionAndInstall() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent(".gemini/config"), withIntermediateDirectories: true)
        #expect(ExternalAgentClient(argument: "antigravity") == .antigravity)
        #expect(ExternalAgentClient(argument: "agy") == .antigravity)

        let before = ExternalAgentSetup.skillsStatus(homeDirectory: home, detectedAgents: [.antigravity])
        let agyBefore = try #require(before.first { $0.id == "antigravity" })
        #expect(agyBefore.state == .notInstalled)
        #expect(agyBefore.destinationPath.hasSuffix("/.gemini/config/skills/ohm/SKILL.md"))

        let after = try ExternalAgentSetup.installSkillsAuto(homeDirectory: home, detectedAgents: [.antigravity])
        let agyAfter = try #require(after.first { $0.id == "antigravity" })
        #expect(agyAfter.state == .installed)
        #expect(FileManager.default.fileExists(atPath: agyAfter.destinationPath))
    }

    @Test("All 9 harnesses install, detect legacy Antigravity and nested Zed, and uninstall cleanly")
    func allNineHarnesses() throws {
        let home = try temporaryHome()
        let project = try temporaryHome()
        defer {
            try? FileManager.default.removeItem(at: home)
            try? FileManager.default.removeItem(at: project)
        }
        let binary = "/Users/test/.local/bin/ohm"
        let setup = ExternalAgentSetup(homeDirectory: home, projectDirectory: project, searchPaths: [])
        #expect(ExternalAgentClient.allCases.count == 9)

        // Seed legacy Antigravity and nested Zed configs before install.
        let legacyAgy = home.appendingPathComponent(".gemini/antigravity/mcp_config.json")
        try FileManager.default.createDirectory(
            at: legacyAgy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #"{"mcpServers":{"ohm":{"command":"/old/ohm","args":["mcp"]}}}"#.write(
            to: legacyAgy, atomically: true, encoding: .utf8)

        let zedConfig = home.appendingPathComponent(".config/zed/settings.json")
        try FileManager.default.createDirectory(
            at: zedConfig.deletingLastPathComponent(), withIntermediateDirectories: true)
        let zedSeed =
            #"{"context_servers":{"ohm":{"command":{"path":"/old/ohm","args":["mcp"]}},"other":{"command":"x","args":[]}}}"#
        try zedSeed.write(to: zedConfig, atomically: true, encoding: .utf8)

        #expect(setup.status(for: .antigravity).registeredCommand == ["/old/ohm", "mcp"])
        #expect(setup.status(for: .zed).registeredCommand == ["/old/ohm", "mcp"])

        for client in ExternalAgentClient.allCases {
            #expect(try setup.install(client: client, binaryPath: binary) != .alreadyInstalled)
            #expect(try setup.install(client: client, binaryPath: binary) == .alreadyInstalled)
            #expect(setup.status(for: client).isCurrent(binaryPath: binary))
        }

        // Legacy Antigravity kept in sync; Zed keeps sibling context_servers; Pi supports project scope.
        let legacyRoot = try #require(OhmJSON.parseObject(try String(contentsOf: legacyAgy, encoding: .utf8)))
        let legacyOhm = (legacyRoot["mcpServers"] as? [String: Any])?["ohm"] as? [String: Any]
        #expect(legacyOhm?["command"] as? String == binary)

        let zedRoot = try #require(OhmJSON.parseObject(try String(contentsOf: zedConfig, encoding: .utf8)))
        let zedServers = try #require(zedRoot["context_servers"] as? [String: Any])
        #expect(zedServers["other"] != nil && (zedServers["ohm"] as? [String: Any])?["command"] as? String == binary)

        #expect(try setup.install(client: .pi, scope: .project, binaryPath: binary) == .installed)
        #expect(FileManager.default.fileExists(atPath: project.appendingPathComponent(".pi/mcp.json").path))

        for client in ExternalAgentClient.allCases {
            #expect(try setup.uninstall(client: client))
            #expect(!setup.status(for: client).isRegistered)
        }
        #expect(
            ((try OhmJSON.parseObject(try String(contentsOf: legacyAgy, encoding: .utf8)))?["mcpServers"]
                as? [String: Any])?["ohm"] == nil)
    }

    @Test("connect, doctor, and disconnect manage CLI link, MCP config, skill, and socket health atomically")
    func connectDoctorDisconnect() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let fm = FileManager.default
        let bundled = home.appendingPathComponent("Ohm.app/Contents/Helpers/ohm")
        try fm.createDirectory(at: bundled.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: bundled)
        let link = home.appendingPathComponent(".local/bin/ohm").path
        let setup = ExternalAgentSetup(homeDirectory: home, searchPaths: [])

        // Create a broken Ohm link first to verify connect auto-heals it.
        try fm.createDirectory(
            atPath: home.appendingPathComponent(".local/bin").path, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: link, withDestinationPath: "/Volumes/Gone/Ohm.app/Contents/Helpers/ohm")

        let connected = try setup.connect(
            target: .client(.antigravity), bundledBinaryPath: bundled.path, linkDestination: link)
        #expect(connected.cliLink == .linked(target: bundled.path, isBroken: false))
        #expect(connected.clients.first?.result == "installed")
        #expect(fm.fileExists(atPath: home.appendingPathComponent(".gemini/config/mcp_config.json").path))
        #expect(fm.fileExists(atPath: home.appendingPathComponent(".gemini/config/skills/ohm/SKILL.md").path))
        #expect(fm.fileExists(atPath: home.appendingPathComponent(".agents/skills/ohm/SKILL.md").path))

        // Live Unix domain socket probe.
        let sockURL = home.appendingPathComponent("mcp.sock")
        let serverFD = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(serverFD >= 0)
        defer { close(serverFD) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(sockURL.path.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in pathBytes.enumerated() { raw[i] = b }
            raw[pathBytes.count] = 0
        }
        let len = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(serverFD, $0, len) }
        }
        try #require(bound == 0 && listen(serverFD, 1) == 0)

        let healthy = setup.doctor(
            expectedBinaryPath: bundled.path, linkDestination: link, socketURL: sockURL,
            environmentPath: "\(home.appendingPathComponent(".local/bin").path):/usr/bin")
        #expect(healthy.isHealthy && healthy.cliOnPath && healthy.socketExists && healthy.socketReachable)

        let unhealthy = setup.doctor(
            expectedBinaryPath: bundled.path, linkDestination: link,
            socketURL: home.appendingPathComponent("nope.sock"),
            environmentPath: "/usr/bin")
        #expect(!unhealthy.isHealthy && !unhealthy.cliOnPath && !unhealthy.socketExists && !unhealthy.socketReachable)

        // Disconnect removes config, managed skills, and unlinks CLI when no clients remain.
        let disconnected = try setup.disconnect(
            target: .client(.antigravity), bundledBinaryPath: bundled.path, linkDestination: link)
        #expect(disconnected.clients.first?.result == "removed")
        #expect(disconnected.cliLink == .missing)
        #expect(!fm.fileExists(atPath: home.appendingPathComponent(".gemini/config/skills/ohm/SKILL.md").path))
        #expect(!fm.fileExists(atPath: home.appendingPathComponent(".agents/skills/ohm/SKILL.md").path))

        // Broken target config prevents connect from leaving a dangling CLI link behind.
        let cursorConfig = home.appendingPathComponent(".cursor/mcp.json")
        try fm.createDirectory(at: cursorConfig.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "{ broken".write(to: cursorConfig, atomically: true, encoding: .utf8)
        #expect(throws: ExternalAgentSetupError.self) {
            try setup.connect(target: .client(.cursor), bundledBinaryPath: bundled.path, linkDestination: link)
        }
        #expect(setup.cliSymlinkHealth(at: link, expectedTarget: bundled.path) == .missing)
        #expect(try String(contentsOf: cursorConfig, encoding: .utf8) == "{ broken")
    }

    @Test("connect falls back to bundled binary when CLI link path is occupied or a broken foreign symlink")
    func connectFallsBackWhenCLILinkOccupied() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let fm = FileManager.default
        let bundled = home.appendingPathComponent("Ohm.app/Contents/Helpers/ohm")
        try fm.createDirectory(at: bundled.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: bundled)
        let link = home.appendingPathComponent(".local/bin/ohm").path
        try fm.createDirectory(
            atPath: home.appendingPathComponent(".local/bin").path, withIntermediateDirectories: true)
        let setup = ExternalAgentSetup(homeDirectory: home, searchPaths: [])

        // Case 1: regular non-Ohm file occupies the CLI path.
        try Data("user-tool".utf8).write(to: URL(fileURLWithPath: link))
        let fileResult = try setup.connect(
            target: .client(.claude), bundledBinaryPath: bundled.path, linkDestination: link)
        #expect(fileResult.binaryPath == bundled.path)
        #expect(fileResult.cliLink == .occupied)
        #expect(setup.status(for: .claude).isCurrent(binaryPath: bundled.path))
        #expect(try String(contentsOfFile: link, encoding: .utf8) == "user-tool")
        try fm.removeItem(atPath: link)

        // Case 2: dangling symlink to a non-Ohm tool occupies the CLI path.
        let danglingTarget = "/opt/other-tool/missing-ohm"
        try fm.createSymbolicLink(atPath: link, withDestinationPath: danglingTarget)
        let linkResult = try setup.connect(
            target: .client(.claude), bundledBinaryPath: bundled.path, linkDestination: link)
        #expect(linkResult.binaryPath == bundled.path)
        #expect(linkResult.cliLink == .foreign(target: danglingTarget, isBroken: true))
        #expect(setup.status(for: .claude).isCurrent(binaryPath: bundled.path))
        #expect(try fm.destinationOfSymbolicLink(atPath: link) == danglingTarget)
    }

    @Test("Standalone Gemini CLI detects ~/.gemini/settings.json without colliding with Antigravity and preserves keys")
    func geminiCLIMergesAndPreservesConfig() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let fm = FileManager.default
        let setup = ExternalAgentSetup(homeDirectory: home, searchPaths: [])
        #expect(ExternalAgentClient(argument: "gemini") == .gemini)
        #expect(ExternalAgentClient(argument: "gemini-cli") == .gemini)

        // Antigravity's folder alone must not falsely detect standalone Gemini CLI.
        try fm.createDirectory(
            at: home.appendingPathComponent(".gemini/config"), withIntermediateDirectories: true)
        #expect(setup.status(for: .antigravity).isDetected)
        #expect(!setup.status(for: .gemini).isDetected)

        let settingsURL = home.appendingPathComponent(".gemini/settings.json")
        let seed =
            #"{"selectedAuthType":"oauth-personal","theme":"Default","mcpServers":{"other":{"command":"x","args":["--flag"]}}}"#
        try seed.write(to: settingsURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o640], ofItemAtPath: settingsURL.path)
        #expect(setup.status(for: .gemini).isDetected)

        let binary = "/Applications/Ohm.app/Contents/Helpers/ohm"
        #expect(try setup.install(client: .gemini, binaryPath: binary) == .installed)
        #expect(setup.status(for: .gemini).isCurrent(binaryPath: binary))
        let merged = try #require(OhmJSON.parseObject(try String(contentsOf: settingsURL, encoding: .utf8)))
        #expect(merged["selectedAuthType"] as? String == "oauth-personal")
        #expect(merged["theme"] as? String == "Default")
        let servers = try #require(merged["mcpServers"] as? [String: Any])
        #expect((servers["other"] as? [String: Any])?["command"] as? String == "x")
        #expect((servers["ohm"] as? [String: Any])?["command"] as? String == binary)
        let perms = try fm.attributesOfItem(atPath: settingsURL.path)[.posixPermissions] as? NSNumber
        #expect(perms?.intValue == 0o640)

        #expect(try setup.uninstall(client: .gemini))
        let after = try #require(OhmJSON.parseObject(try String(contentsOf: settingsURL, encoding: .utf8)))
        #expect(after["selectedAuthType"] as? String == "oauth-personal")
        #expect((after["mcpServers"] as? [String: Any])?["other"] != nil)
        #expect((after["mcpServers"] as? [String: Any])?["ohm"] == nil)
    }

    // MARK: - Parsing

    @Test("browse, computer and skills arguments parse, and malformed ones are refused")
    func parsing() throws {
        #expect(OhmCLIArgParser.routeTopLevel(["browse", "script"]) == .subcommand("browse", ["script"]))
        #expect(OhmCLIArgParser.routeTopLevel(["computer", "apps"]) == .subcommand("computer", ["apps"]))

        #expect(try OhmCLIArgParser.parseBrowse(["script"]) == OhmCLIBrowseScript(source: .stdin))
        let script = try OhmCLIArgParser.parseBrowse(["script", "--close", "-e", "-1"])
        #expect(script == OhmCLIBrowseScript(source: .code("-1"), closesTabs: true))
        #expect(try OhmCLIArgParser.parseBrowse(["script", "--file", "a.js"]).source == .file("a.js"))
        for bad in [[], ["run"], ["script", "-e"], ["script", "1+1"], ["script", "-e", "1", "--file", "a.js"]] {
            #expect(throws: AgentSessionRegistryError.self, "\(bad)") { try OhmCLIArgParser.parseBrowse(bad) }
        }
        #expect(OhmCLIBrowseScript.splitReply("a\nb\n[1]").logs == "a\nb")
        #expect(OhmCLIBrowseScript.splitReply("a\nb\n[1]").valueJSON == "[1]")

        let click = try OhmCLIArgParser.parseComputer(
            ["act", "--do", "click", "--app", "Notes", "--x", "-12.5", "--y", "40", "--modifiers", "cmd,shift"])
        #expect(click.action == .act)
        #expect(
            click.arguments == [
                "do": .string("click"), "app": .string("Notes"), "x": .number(-12.5), "y": .number(40),
                "modifiers": .array([.string("command"), .string("shift")]),
            ])
        #expect(click.toolArguments["action"] as? String == "act")
        #expect(
            try OhmCLIArgParser.parseComputer(["state", "--bundle-id", "com.apple.Notes", "--open", "true"])
                .arguments["open"] == .bool(true))
        for bad in [
            [], ["act"], ["state"], ["act", "--do", "click", "--app", "Notes", "--x", "1"],
            ["act", "--do", "type", "--app", "Notes"], ["state", "--app", "Notes", "--pid", "x"],
            ["windows", "--all", "1"], ["act", "--do", "key", "--app", "Notes", "--key"],
        ] {
            #expect(throws: (any Error).self, "\(bad)") { try OhmCLIArgParser.parseComputer(bad) }
        }

        #expect(try OhmCLIArgParser.parseSkills(["install"]) == .installAuto)
        #expect(try OhmCLIArgParser.parseSkills(["install", "--auto"]) == .installAuto)
        #expect(try OhmCLIArgParser.parseSkills(["status", "--json"]) == .status(asJSON: true))
        #expect(throws: AgentSessionRegistryError.self) { try OhmCLIArgParser.parseSkills(["install", "--bogus"]) }
    }
}

// MARK: - Script Tabs

@Suite("withTab, withTabs and closeTabsOnExit")
struct ScriptOwnedTabTests {
    @Test("withTab loads its own tab, binds every call to it, and closes it")
    func withTabBindsAndCloses() async throws {
        let bridge = ScriptBridge()
        let repl = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: bridge), timeoutSeconds: 5)
        let result = try await repl.evaluate(
            """
            await withTab('https://a.example.com/', async (p) => {
              await p.fill('e1', 'hi');
              return [await p.title(), await p.text()];
            })
            """)
        #expect(result.valueJSON == #"["a.example.com","One\n\nTwo"]"#)
        let tab = try #require(await bridge.opened.first)
        #expect(tab.isBackground)
        #expect(await bridge.settled == [tab.id])
        #expect(await bridge.acts.map(\.tabID) == [tab.id])
        #expect(await bridge.acts.map(\.clearFirst) == [true])
        #expect(await bridge.closed == [tab.id])
    }

    @Test("withTab closes its tab when the function throws")
    func withTabClosesOnError() async throws {
        let bridge = ScriptBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let repl = OhmJSREPL(dispatcher: dispatcher, timeoutSeconds: 5)
        await #expect(throws: OhmJSREPLError.jsException("Error: boom")) {
            try await repl.evaluate("await withTab('https://a.example.com/', () => { throw new Error('boom') })")
        }
        #expect(await bridge.waitUntilClosed(1))
        #expect(await dispatcher.attachedTabIDs.isEmpty)
    }

    @Test(
        "A timeout closes the script's tabs, including one still opening",
        arguments: [
            (0, "await withTab('https://a.example.com/', () => sleep(5000))"),
            (1200, "await withTab('https://a.example.com/', () => sleep(5000))"),
            (1200, "closeTabsOnExit(); await openBackgroundTab('https://a.example.com/')"),
        ])
    func timeoutClosesTabs(openDelayMs: Int, script: String) async throws {
        let bridge = ScriptBridge(openDelay: .milliseconds(openDelayMs))
        let repl = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: bridge), timeoutSeconds: 0.8)
        await #expect(throws: OhmJSREPLError.self) { try await repl.evaluate(script) }
        #expect(await bridge.waitUntilClosed(1))
    }

    @Test("withTabs keeps the order of its URLs and reports a failed page without losing the others")
    func withTabsOrderAndErrors() async throws {
        let bridge = ScriptBridge()
        let repl = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: bridge), timeoutSeconds: 5)
        let hosts = ["a", "b", "down", "c", "d", "e"]
        let urls = hosts.map { "'https://\($0).example.com/'" }.joined(separator: ",")
        let result = try await repl.evaluate("await withTabs([\(urls)], (p) => p.title())")
        let rows = try #require(JSONSerialization.jsonObject(with: Data(result.valueJSON.utf8)) as? [Any])
        #expect(rows.map { $0 as? String } == ["a", "b", nil, "c", "d", "e"].map { $0.map { "\($0).example.com" } })
        #expect((rows[2] as? [String: String])?["url"] == "https://down.example.com/")
        #expect(await bridge.opened.count == 5)
        #expect(await bridge.leaked == 0)
    }

    @Test("ohm browse script --close closes the tabs a script opened; without it they stay")
    func closeTabsOnExit() async throws {
        for closes in [true, false] {
            let bridge = ScriptBridge()
            let repl = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: bridge), timeoutSeconds: 5)
            let script = OhmCLIBrowseScript(source: .stdin, closesTabs: closes)
            let result = try await repl.evaluate(
                script.wrapped(
                    """
                    const tab = await openBackgroundTab('https://a.example.com/')
                    await openAll(['https://b.example.com/', 'https://c.example.com/'])
                    await tab.title()
                    """))
            #expect(result.valueJSON == #""a.example.com""#)
            #expect(await bridge.opened.count == 3)
            #expect(await bridge.leaked == (closes ? 0 : 3))
        }
    }

    @Test("ohm repl --keep-tab leaves every tab a script opened or used, withTab's too, even when it fails")
    func keepTabsOnExit() async throws {
        #expect(try OhmCLIArgParser.parseREPL(["1", "+", "1"]) == OhmCLIREPLScript(code: "1 + 1", keepsTabs: false))
        #expect(throws: AgentSessionRegistryError.self) { try OhmCLIArgParser.parseREPL(["--keep-tab"]) }
        let code = """
            const own = await withTab('https://a.example.com/', (p) => p.title())
            await openBackgroundTab('https://b.example.com/')
            await (await attachBrowserTab('SEEN')).title()
            closeTabsOnExit()
            throw new Error(own)
            """
        for (arguments, keeps) in [([code], false), (["--keep-tab", code], true), ([code, "--keep-tab"], true)] {
            let bridge = ScriptBridge()
            let repl = OhmJSREPL(dispatcher: AgentToolDispatcher(bridge: bridge), timeoutSeconds: 5)
            let script = try OhmCLIArgParser.parseREPL(arguments)
            #expect(script.keepsTabs == keeps)
            let wrapped = script.wrapped.replacing("SEEN", with: bridge.visible.id.uuidString)
            await #expect(throws: OhmJSREPLError.jsException("Error: a.example.com")) {
                try await repl.evaluate(wrapped)
            }
            let opened = await Set(bridge.opened.map(\.id))
            #expect(opened.count == 2)
            #expect(await bridge.leaked == (keeps ? 2 : 1))
            #expect(repl.keptTabs == (keeps ? opened.union([bridge.visible.id]) : []))
        }
    }

    @Test("A script's tab stays open while a person is driving")
    func humanTakeoverKeepsTab() async throws {
        let bridge = ScriptBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let repl = OhmJSREPL(dispatcher: dispatcher, timeoutSeconds: 5)
        let run = Task { try await repl.evaluate("await withTab('https://a.example.com/', () => sleep(5000))") }
        for _ in 0..<800 where await bridge.settled.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        try #require(await !bridge.settled.isEmpty)
        await dispatcher.humanTakeover()
        _ = await run.result
        try await Task.sleep(for: .milliseconds(50))
        #expect(await bridge.leaked == 1)
    }
}

// MARK: - Computer Use

@Suite("computer tool gate")
struct ComputerToolGateTests {
    private func call(_ arguments: [String: Any]) -> AgentToolCall {
        AgentToolCall(name: "computer", argumentsJSON: OhmJSON.string(arguments))
    }

    @Test("Off by default, and never in a Private Space, directly or from the REPL")
    func offAndPrivate() async throws {
        #expect(!AgentPolicyContext().computerUseEnabled)
        for (context, reason) in [
            (AgentPolicyContext(trustDialMode: .handsFree), "Computer use is off"),
            (
                AgentPolicyContext(isPrivateSpace: true, trustDialMode: .handsFree, computerUseEnabled: true),
                AgentDispatchError.privateSpaceReadBlocked.description
            ),
            (AgentPolicyContext(trustDialMode: .look, computerUseEnabled: true), "is not allowed in Read only mode"),
        ] {
            let bridge = ScriptBridge()
            let dispatcher = AgentToolDispatcher(bridge: bridge)
            let direct = await dispatcher.dispatch(call(["action": "apps"]), context: context)
            #expect(direct.isError && direct.contentJSON.contains(reason), "\(direct.contentJSON)")
            #expect(
                reason != "Computer use is off"
                    || OhmSocketClient.toolErrorMessage(direct.contentJSON).hasPrefix("Computer use is off."))
            let repl = OhmJSREPL(dispatcher: dispatcher, timeoutSeconds: 5)
            await #expect(throws: OhmJSREPLError.self) {
                try await repl.evaluate("await computer('tree', { app: 'Notes' })", context: context)
            }
            #expect(await bridge.computerCalls.isEmpty)
        }
    }

    @Test("Reads run once enabled; actions ask first, and a refusal never reaches the app")
    func approval() async throws {
        let bridge = ScriptBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let asked = Mutex<[AgentApprovalRequest]>([])
        func context(_ answer: Bool) -> AgentPolicyContext {
            AgentPolicyContext(
                computerUseEnabled: true,
                approvalHandler: { request in
                    asked.withLock { $0.append(request) }
                    return answer
                })
        }
        let repl = OhmJSREPL(dispatcher: dispatcher, timeoutSeconds: 5)
        #expect(try await repl.evaluate("(await computer('windows')).ok", context: context(false)).valueJSON == "true")
        #expect(asked.withLock { $0.isEmpty })

        let type = call(["action": "act", "do": "type", "app": "Notes", "bundleId": "com.apple.Notes", "text": "hello"])
        #expect(await dispatcher.dispatch(type, context: context(false)).isError)
        #expect(await bridge.computerCalls.map(\.action) == ["windows"])
        // A no holds until the person asks for something new.
        #expect(await dispatcher.dispatch(type, context: context(true)).isError)
        await dispatcher.resetScopeForNewRun()
        #expect(await !dispatcher.dispatch(type, context: context(true)).isError)
        #expect(await bridge.computerActions == ["windows", "act"])
        let request = try #require(asked.withLock { $0.last })
        #expect(request.computer?.app == ComputerApp(name: "Notes", bundleID: "com.apple.Notes"))
        #expect(request.domain.isEmpty)

        // Stop ends computer use too.
        await dispatcher.stopComputerUse()
        #expect(await dispatcher.dispatch(call(["action": "state", "app": "Notes"]), context: context(true)).isError)
        #expect(await bridge.computerActions.count == 2)
    }

    @Test("Protected apps are refused, and apps that run commands ask in Full Access while that switch is off")
    func protectedApps() async throws {
        let bridge = ScriptBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let handsFree = AgentPolicyContext(trustDialMode: .handsFree, computerUseEnabled: true)
        for target in [
            ["app": "Ohm"], ["bundleId": "app.ohm.browser"], ["app": "/System/Applications/Passwords.app"],
            ["app": "Notes", "bundleId": "com.1password.1password"], ["app": "com.apple.keychainaccess"],
        ] {
            let result = await dispatcher.dispatch(call(target.merging(["action": "state"]) { $1 }), context: handsFree)
            #expect(
                result.isError && result.contentJSON.contains("Computer use never reaches Ohm itself"), "\(target)")
        }
        for target in [["app": "Terminal"], ["app": "Notes", "bundleId": "com.googlecode.iterm2"]] {
            let result = await dispatcher.dispatch(
                call(target.merging(["action": "act", "do": "type", "text": "ls"]) { $1 }), context: handsFree)
            #expect(result.isError && result.contentJSON.contains("Approval required"), "\(target)")
        }
        #expect(await bridge.computerCalls.isEmpty)
        // An app is used only once someone who can answer allows it, whatever the mode.
        let click = call(["action": "act", "do": "click", "app": "Notes", "ref": "e5"])
        #expect(await dispatcher.dispatch(click, context: handsFree).isError)
        #expect(await bridge.computerCalls.isEmpty)
    }

    @Test("Steps ask once and list every step, stay in their app, and end at a failure or a stop")
    func steps() async throws {
        let bridge = ScriptBridge()
        let dispatcher = AgentToolDispatcher(bridge: bridge)
        let asked = Mutex<[AgentApprovalRequest]>([])
        let context = AgentPolicyContext(
            computerUseEnabled: true,
            approvalHandler: { request in
                asked.withLock { $0.append(request) }
                return true
            })
        func steps(_ list: [[String: Any]]) -> AgentToolCall {
            call(["action": "steps", "app": "Notes", "steps": list])
        }
        let list: [[String: Any]] = [
            ["action": "click", "ref": "c1", "bundleId": "com.apple.Terminal"], ["action": "type", "text": "hello"],
            ["action": "state"],
        ]
        #expect(await !dispatcher.dispatch(steps(list), context: context).isError)
        #expect(await bridge.computerActions == ["act", "act", "state"])
        #expect(await bridge.computerCalls.allSatisfy { $0.arguments["app"] == .string("Notes") })
        #expect(await bridge.computerCalls.allSatisfy { $0.arguments["bundleId"] == nil })
        let requests = asked.withLock { $0 }
        #expect(requests.count == 1)
        #expect(requests.first?.detail?.contains("2. Type “hello”") == true)

        for bad: [[String: Any]] in [[], [["action": "steps"]], [["action": "apps"]], [["action": "click"]]] {
            #expect(await dispatcher.dispatch(steps(bad), context: context).isError)
        }
        #expect(await bridge.computerActions.count == 3)

        await bridge.setOnComputer { if $0 == "act" { throw BrowserBridgeError.scriptError("gone") } }
        let failed = await dispatcher.dispatch(steps(list + [["action": "key", "key": "Tab"]]), context: context)
        #expect(failed.contentJSON.contains("Step 1 of 4"))
        #expect(await bridge.computerActions.count == 4)

        await bridge.setOnComputer { _ in await dispatcher.stopComputerUse() }
        #expect(await dispatcher.dispatch(steps(Array(list.reversed())), context: context).isError)
        #expect(await bridge.computerActions.count == 5)
    }

    @Test("A screenshot is saved as a private file, and its image never enters the reply")
    func screenshot() async throws {
        let directory = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: directory) }
        let image = Data("png".utf8)
        let bridge = ScriptBridge(
            computerReply: OhmJSON.string(["base64PNG": image.base64EncodedString(), "width": 10]))
        let dispatcher = AgentToolDispatcher(bridge: bridge, artifactsDirectory: directory)
        let result = await dispatcher.dispatch(
            call(["action": "state", "app": "Notes", "picture": true]),
            context: AgentPolicyContext(computerUseEnabled: true, approvalHandler: { _ in true }))
        let reply = try #require(OhmJSON.parseObject(result.contentJSON))
        #expect(reply["base64PNG"] == nil && reply["width"] as? Int == 10)
        let path = try #require(reply["path"] as? String)
        #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == image)
        let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
    }
}
