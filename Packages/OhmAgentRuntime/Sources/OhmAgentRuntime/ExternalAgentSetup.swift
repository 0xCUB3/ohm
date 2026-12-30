import CryptoKit
import Darwin
import Foundation
import OhmCore
import OhmMemory

/// AI apps that can use Ohm as an MCP server. All config formats and command strings live here so `Apps/` code
/// only calls these APIs.
public enum ExternalAgentClient: String, CaseIterable, Sendable, Codable, Identifiable {
    case claude
    case codex
    case cursor
    case opencode
    case antigravity = "agy"
    case gemini
    case pi
    case windsurf
    case zed

    // MARK: - Types

    struct Spec {
        let name: String
        let bins: [String]
        let section: String
        let userPath: String
        let projectPath: String?
        let markers: [String]
    }

    // MARK: - Variables

    public var id: String { rawValue }
    public var displayName: String { spec.name }
    public var supportedScopes: [ExternalAgentScope] { spec.projectPath == nil ? [.user] : [.user, .project] }
    public var supportsInstall: Bool { true }
    var executableNames: [String] { spec.bins }
    var jsonSectionKey: String { spec.section }

    /// Single source of truth for each harness's display name, executables, JSON key, config paths, and detection markers.
    var spec: Spec {
        switch self {
        case .claude:
            .init(
                name: "Claude Code", bins: ["claude"], section: "mcpServers",
                userPath: ".claude.json", projectPath: ".mcp.json", markers: [".claude"])
        case .codex:
            .init(
                name: "Codex", bins: ["codex"], section: "mcpServers",
                userPath: ".codex/config.toml", projectPath: nil, markers: [".codex"])
        case .cursor:
            .init(
                name: "Cursor", bins: ["cursor-agent", "cursor"], section: "mcpServers",
                userPath: ".cursor/mcp.json", projectPath: ".cursor/mcp.json",
                markers: [".cursor", "/Applications/Cursor.app"])
        case .opencode:
            .init(
                name: "OpenCode", bins: ["opencode"], section: "mcp",
                userPath: ".config/opencode/opencode.json", projectPath: "opencode.json",
                markers: [".config/opencode"])
        case .antigravity:
            .init(
                name: "Antigravity", bins: ["agy", "antigravity"], section: "mcpServers",
                userPath: ".gemini/config/mcp_config.json", projectPath: nil,
                markers: [".gemini/config", ".gemini/antigravity", "/Applications/Antigravity.app"])
        case .gemini:
            .init(
                name: "Gemini CLI", bins: ["gemini"], section: "mcpServers",
                userPath: ".gemini/settings.json", projectPath: nil,
                markers: [".gemini/settings.json"])
        case .pi:
            .init(
                name: "Pi", bins: ["pi"], section: "mcpServers",
                userPath: ".pi/agent/mcp.json", projectPath: ".pi/mcp.json", markers: [".pi/agent", ".pi"])
        case .windsurf:
            .init(
                name: "Windsurf", bins: ["windsurf"], section: "mcpServers",
                userPath: ".codeium/windsurf/mcp_config.json", projectPath: nil,
                markers: [".codeium/windsurf", "/Applications/Windsurf.app"])
        case .zed:
            .init(
                name: "Zed", bins: ["zed"], section: "context_servers",
                userPath: ".config/zed/settings.json", projectPath: nil,
                markers: [".config/zed", "/Applications/Zed.app"])
        }
    }

    // MARK: - Initializers

    /// Accepts `claude`, `claude-code`, `cursor`, `agy`, `pi`, `windsurf`, `zed`, ... (case-insensitive).
    public init?(argument: String) {
        let lower = argument.lowercased()
        guard
            let match = Self(rawValue: lower)
                ?? Self.allCases.first(where: {
                    $0.executableNames.contains(lower)
                        || lower == $0.displayName.lowercased().replacingOccurrences(of: " ", with: "-")
                })
        else { return nil }
        self = match
    }
}

public enum ExternalAgentScope: String, CaseIterable, Sendable, Codable {
    /// The app's per-user config (`~/.claude.json`, `~/.codex/config.toml`, `~/.cursor/mcp.json`, ...).
    case user
    /// The current project's config (`.mcp.json`, `.cursor/mcp.json`, `opencode.json`, `.pi/mcp.json`).
    case project
}

/// Target for unified connect/disconnect operations.
public enum ExternalAgentTarget: Sendable, Equatable {
    case client(ExternalAgentClient)
    case allDetected

    public init?(argument: String) {
        if argument.lowercased() == "all" {
            self = .allDetected
        } else if let client = ExternalAgentClient(argument: argument) {
            self = .client(client)
        } else {
            return nil
        }
    }
}

public struct ExternalAgentClientStatus: Sendable, Equatable, Codable, Identifiable {
    public var id: ExternalAgentClient { client }
    public let client: ExternalAgentClient
    public let displayName: String
    public let isDetected: Bool
    public let executablePath: String?
    public let configPath: String?
    public let isRegistered: Bool
    public let registeredCommand: [String]?

    /// True when the registered entry runs `binaryPath mcp` exactly (no stale path, no `--socket`/`--nonce`).
    public func isCurrent(binaryPath: String) -> Bool {
        registeredCommand == [binaryPath] + ExternalAgentSetup.serverArguments
    }
}

public enum ExternalAgentInstallResult: String, Sendable, Codable, Equatable {
    case installed
    case updated
    case alreadyInstalled
}

public enum CLISymlinkStatus: Sendable, Equatable {
    case missing
    case linked
    case linkedElsewhere(String)
    case foreign(String)
    case occupied
}

/// Detailed CLI symlink health distinguishing live links from dangling/broken ones.
public enum CLISymlinkHealth: Sendable, Equatable, Codable {
    case missing
    case linked(target: String, isBroken: Bool)
    case linkedElsewhere(target: String, isBroken: Bool)
    case foreign(target: String, isBroken: Bool)
    case occupied

    public var isBroken: Bool {
        switch self {
        case .linked(_, let broken), .linkedElsewhere(_, let broken), .foreign(_, let broken): broken
        case .missing, .occupied: false
        }
    }

    public var status: CLISymlinkStatus {
        switch self {
        case .missing: .missing
        case .linked: .linked
        case .linkedElsewhere(let target, _): .linkedElsewhere(target)
        case .foreign(let target, _): .foreign(target)
        case .occupied: .occupied
        }
    }
}

/// Ohm's skill file in one coding agent's skills folder.
public struct ManagedSkillTargetStatus: Sendable, Codable, Equatable, Identifiable {
    public enum State: String, Sendable, Codable, Equatable, CaseIterable {
        case installed
        case stale
        case edited
        case foreign
        case removedByUser
        case notInstalled
        case agentNotDetected

        public var isOutdated: Bool { self == .stale }
    }

    public let id: String
    public let agentName: String
    public let destinationPath: String
    public let state: State
}

/// Outcome of a unified `connect(target:)` or `disconnect(target:)` call.
public struct ExternalAgentConnectResult: Sendable, Equatable, Codable {
    public struct ClientOutcome: Sendable, Equatable, Codable, Identifiable {
        public var id: ExternalAgentClient { client }
        public let client: ExternalAgentClient
        public let result: String
        public let configPath: String?
    }

    public let binaryPath: String
    public let cliLink: CLISymlinkHealth
    public let clients: [ClientOutcome]
    public let skills: [ManagedSkillTargetStatus]
}

/// Live health snapshot of Ohm's CLI symlink, PATH visibility, socket, MCP configs, and skills.
public struct ExternalAgentDoctorReport: Sendable, Equatable, Codable {
    public let cliLink: CLISymlinkHealth
    public let cliOnPath: Bool
    public let pathDirectories: [String]
    public let socketPath: String
    public let socketExists: Bool
    public let socketReachable: Bool
    public let expectedBinaryPath: String
    public let clients: [ExternalAgentClientStatus]
    public let skills: [ManagedSkillTargetStatus]

    public var isHealthy: Bool {
        if case .linked(_, false) = cliLink { return cliOnPath && socketReachable }
        return false
    }
}

public enum ExternalAgentSetupError: LocalizedError, Sendable, Equatable {
    case unsupported(ExternalAgentClient, ExternalAgentScope)
    case unreadableConfig(path: String, reason: String)
    case writeFailed(path: String, reason: String)
    case pathOccupied(String)

    public var errorDescription: String? {
        switch self {
        case .unsupported(let client, let scope):
            "Ohm can't add itself to \(client.displayName) for the \(scope.rawValue) scope."
        case .unreadableConfig(let path, let reason):
            "Couldn't read \(path) (\(reason)). Fix or move the file, then try again."
        case .writeFailed(let path, let reason): "Couldn't write \(path) (\(reason))."
        case .pathOccupied(let path): "\(path) already exists and isn't a link to Ohm; move it away first."
        }
    }
}

/// Detects AI apps and registers `<binary> mcp` with them idempotently. The entry never carries `--socket` or
/// `--nonce`: the bridge finds Ohm's default socket and reads the `0600` key file itself.
public struct ExternalAgentSetup: Sendable {
    // MARK: - Types

    private struct FileSnapshot {
        let url: URL
        let existed: Bool
        let data: Data?
        let permissions: Int?
    }

    private struct ManagedSkillTarget {
        let id: String
        let displayName: String
        let client: ExternalAgentClient?
        let root: [String]
        var pathComponents: [String] { root + ["skills", "ohm", "SKILL.md"] }
    }

    private struct SkillMutation {
        static let refresh = Self(allowed: [.stale, .installed])
        static let install = Self(allowed: [.stale, .installed, .notInstalled])
        static let connect = Self(allowed: [.stale, .installed, .notInstalled, .removedByUser])
        static let uninstall = Self(allowed: [.stale, .installed], removes: true)

        let allowed: Set<ManagedSkillTargetStatus.State>
        var removes = false
    }

    /// What Ohm last wrote for each target, so it can tell its own copy from an edited, deleted or foreign one.
    private struct SkillManifest: Codable, Equatable {
        struct Entry: Codable, Equatable {
            var path: String
            var sha256: String
        }
        var version = 1
        var skills: [String: Entry] = [:]
    }

    // MARK: - Static Variables

    public static let serverName = "ohm"
    public static let serverArguments = ["mcp"]
    public static let defaultCLILinkPath = "~/.local/bin/ohm"

    private static let hexDigits = Array("0123456789abcdef".utf8)
    private static let shellSafeChars = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "/._-:=@+"))
    private static let manifestDecoder = JSONDecoder()
    private static let manifestEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    /// Universal `~/.agents/skills/ohm/SKILL.md` (read by Zed, Windsurf, Codex, OpenCode, Pi) plus dedicated paths.
    private static let skillTargets: [ManagedSkillTarget] = [
        .init(id: "agents", displayName: "Shared Agents", client: nil, root: [".agents"]),
        .init(id: "claude", displayName: "Claude Code", client: .claude, root: [".claude"]),
        .init(id: "codex", displayName: "Codex", client: .codex, root: [".codex"]),
        .init(id: "antigravity", displayName: "Antigravity", client: .antigravity, root: [".gemini", "config"]),
        .init(id: "cursor", displayName: "Cursor", client: .cursor, root: [".cursor"]),
        .init(id: "opencode", displayName: "OpenCode", client: .opencode, root: [".config", "opencode"]),
        .init(id: "pi", displayName: "Pi", client: .pi, root: [".pi", "agent"]),
    ]

    static var agentSkillFile: String { AskPack.current[.agentSkill] + "\n" }

    // MARK: - Variables

    public var homeDirectory: URL
    public var projectDirectory: URL
    public var searchPaths: [String]

    // MARK: - Initializers

    /// Pass temp directories in tests; real configs are only touched with the defaults.
    public init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        projectDirectory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true),
        searchPaths: [String]? = nil
    ) {
        self.homeDirectory = homeDirectory.standardizedFileURL
        self.projectDirectory = projectDirectory.standardizedFileURL
        if let searchPaths {
            self.searchPaths = searchPaths
            return
        }
        let home = homeDirectory.path
        let envPaths = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        // GUI apps get a bare PATH, so look where these CLIs usually install too.
        let wellKnown = [
            "\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.claude/local", "\(home)/.bun/bin",
            "\(home)/.npm-global/bin", "\(home)/.cursor/bin", "\(home)/.opencode/bin", "\(home)/.antigravity/bin",
        ]
        var seen = Set<String>()
        self.searchPaths = (envPaths + wellKnown).filter { seen.insert($0).inserted }
    }

    // MARK: - Actions - Detection

    public func detectClients() -> [ExternalAgentClientStatus] { ExternalAgentClient.allCases.map { status(for: $0) } }

    public func status(for client: ExternalAgentClient, scope: ExternalAgentScope = .user) -> ExternalAgentClientStatus
    {
        let executable = client.executableNames.lazy.compactMap(findExecutable).first
        let url = try? configURL(for: client, scope: scope)
        let registered =
            (url.flatMap { try? registeredCommand(for: client, at: $0) } ?? nil)
            ?? (legacyURL(for: client, scope: scope).flatMap { try? registeredCommand(for: client, at: $0) } ?? nil)
        return ExternalAgentClientStatus(
            client: client, displayName: client.displayName,
            isDetected: executable != nil || markerExists(for: client),
            executablePath: executable, configPath: url?.path,
            isRegistered: registered != nil, registeredCommand: registered)
    }

    public func configURL(for client: ExternalAgentClient, scope: ExternalAgentScope) throws -> URL {
        switch scope {
        case .user: return home(client.spec.userPath)
        case .project:
            guard let projectPath = client.spec.projectPath else {
                throw ExternalAgentSetupError.unsupported(client, scope)
            }
            return projectDirectory.appendingPathComponent(projectPath)
        }
    }

    private func legacyURL(for client: ExternalAgentClient, scope: ExternalAgentScope) -> URL? {
        client == .antigravity && scope == .user ? home(".gemini/antigravity/mcp_config.json") : nil
    }

    /// Every user config file `client` may read.
    func userConfigURLs(for client: ExternalAgentClient) -> [URL] {
        [home(client.spec.userPath), legacyURL(for: client, scope: .user)].compactMap(\.self)
    }

    private func resolvedTargetURLs(for client: ExternalAgentClient, scope: ExternalAgentScope) throws -> [URL] {
        var urls = [try configURL(for: client, scope: scope).resolvingSymlinksInPath()]
        if let legacy = legacyURL(for: client, scope: scope)?.resolvingSymlinksInPath(),
            FileManager.default.fileExists(atPath: legacy.path)
        {
            urls.append(legacy)
        }
        return urls
    }

    // MARK: - Actions - Install / Uninstall

    /// Registers `<binaryPath> mcp` as the `ohm` server, replacing a stale entry and keeping everything else.
    @discardableResult
    public func install(client: ExternalAgentClient, scope: ExternalAgentScope = .user, binaryPath: String) throws
        -> ExternalAgentInstallResult
    {
        try updateRegistration(client, scope: scope, binaryPath: expand(binaryPath)) ?? .alreadyInstalled
    }

    /// Removes the `ohm` entry; returns false when there was none.
    @discardableResult
    public func uninstall(client: ExternalAgentClient, scope: ExternalAgentScope = .user) throws -> Bool {
        try updateRegistration(client, scope: scope, binaryPath: nil) != nil
    }

    private func updateRegistration(
        _ client: ExternalAgentClient, scope: ExternalAgentScope, binaryPath: String?
    ) throws -> ExternalAgentInstallResult? {
        let expected = binaryPath.map { [$0] + Self.serverArguments }
        let urls = try resolvedTargetURLs(for: client, scope: scope)
        var result: ExternalAgentInstallResult?
        for url in urls {
            let current = try registeredCommand(for: client, at: url)
            guard current != expected else { continue }
            try writeEntry(for: client, scope: scope, at: url, binaryPath: binaryPath)
            if result == nil { result = current == nil && url == urls.first ? .installed : .updated }
        }
        return result
    }

    // MARK: - Actions - Unified Connect / Disconnect / Doctor

    /// Repairs a missing CLI and refreshes only registrations Ohm manages. A current command can still
    /// have an older skill, and the person may have edited or removed either one independently.
    public func refreshConnections(bundledBinaryPath: String, known: Set<String>?) -> [ExternalAgentClientStatus] {
        let binary = expand(bundledBinaryPath)
        let link = expand(Self.defaultCLILinkPath)
        switch cliSymlinkHealth(expectedTarget: binary) {
        case .missing, .linkedElsewhere(_, true):
            _ = try? installCLISymlink(from: binary)
        case .linked, .linkedElsewhere(_, false), .foreign, .occupied:
            break
        }
        let clients = detectClients()
        guard clients.contains(where: \.isRegistered) else { return clients }
        var connected = Set<ExternalAgentClient>()
        for status in clients where status.isDetected {
            if status.isRegistered {
                connected.insert(status.client)
                guard let command = status.registeredCommand?.first else { continue }
                let path = expand(command)
                guard path != link, path != binary, Self.isBundledCLI(path),
                    (try? ownsRegistration(status.client, binaryPath: command)) == true
                else { continue }
            } else if known?.contains(status.client.rawValue) != false {
                continue
            }
            _ = try? connect(
                [status.client], scope: .user, bundledBinaryPath: binary, linkDestination: link,
                manifestURL: nil, skills: status.isRegistered ? .refresh : .install)
        }
        // Uninstalling a skill also removes its manifest entry. Only refresh copies that are still present.
        _ = try? Self.mutateSkills(
            targetIDs: nil, homeDirectory: homeDirectory, detectedAgents: connected, manifestURL: nil, mode: .refresh)
        return clients
    }

    /// An old bundle path alone doesn't make a custom server entry ours to rewrite.
    private func ownsRegistration(_ client: ExternalAgentClient, binaryPath: String) throws -> Bool {
        for url in try resolvedTargetURLs(for: client, scope: .user)
        where FileManager.default.fileExists(atPath: url.path) {
            if client == .codex {
                let lines = Self.lines(try readText(url))
                guard let block = Self.codexBlockRange(in: lines) else { return false }
                return lines[block].elementsEqual(Self.lines(Self.codexBlock(binaryPath: binaryPath)).dropLast())
            }
            let root = try readJSONObject(url)
            let servers = root[client.jsonSectionKey] as? [String: Any]
            guard let entry = servers?[Self.serverName] as? NSDictionary,
                entry.isEqual(to: Self.jsonEntry(for: client, binaryPath: binaryPath))
            else { return false }
        }
        return true
    }

    /// Links the CLI (for user scope), writes MCP config(s), and installs `SKILL.md` in one rollback-safe operation.
    @discardableResult
    public func connect(
        target: ExternalAgentTarget, scope: ExternalAgentScope = .user, bundledBinaryPath: String,
        linkDestination: String = ExternalAgentSetup.defaultCLILinkPath, manifestURL: URL? = nil
    ) throws -> ExternalAgentConnectResult {
        try connect(
            resolveClients(for: target, scope: scope, installing: true), scope: scope,
            bundledBinaryPath: bundledBinaryPath, linkDestination: linkDestination, manifestURL: manifestURL,
            skills: .connect)
    }

    private func connect(
        _ clients: [ExternalAgentClient], scope: ExternalAgentScope, bundledBinaryPath: String,
        linkDestination: String, manifestURL: URL?, skills mode: SkillMutation
    ) throws -> ExternalAgentConnectResult {
        let linkPath = expand(linkDestination)
        let previousLink = cliSymlinkHealth(at: linkPath, expectedTarget: bundledBinaryPath)
        var resolvedBinary = expand(bundledBinaryPath)
        if scope == .user {
            do {
                if try installCLISymlink(from: resolvedBinary, to: linkPath) == .linked { resolvedBinary = linkPath }
            } catch ExternalAgentSetupError.pathOccupied {
                // A foreign link or file belongs to the person. Register the bundled tool directly.
            }
        }
        let snapshots = snapshotConfigs(for: clients, scope: scope, manifestURL: manifestURL)
        do {
            let outcomes = try clients.map { client in
                let result = try install(client: client, scope: scope, binaryPath: resolvedBinary)
                return ExternalAgentConnectResult.ClientOutcome(
                    client: client, result: result.rawValue, configPath: try? configURL(for: client, scope: scope).path)
            }
            let skills =
                scope == .user && !clients.isEmpty
                ? try Self.mutateSkills(
                    targetIDs: skillTargetIDs(for: clients, includeShared: true),
                    homeDirectory: homeDirectory, detectedAgents: Set(clients), manifestURL: manifestURL,
                    mode: mode)
                : Self.skillsStatus(homeDirectory: homeDirectory, manifestURL: manifestURL)
            return ExternalAgentConnectResult(
                binaryPath: resolvedBinary, cliLink: cliSymlinkHealth(at: linkPath, expectedTarget: bundledBinaryPath),
                clients: outcomes, skills: skills)
        } catch {
            restoreSnapshots(snapshots)
            if scope == .user {
                if previousLink == .missing {
                    _ = try? removeCLISymlink(from: bundledBinaryPath, at: linkPath)
                } else if case .linkedElsewhere(let oldTarget, _) = previousLink {
                    _ = try? installCLISymlink(from: oldTarget, to: linkPath)
                }
            }
            throw error
        }
    }

    /// Removes Ohm MCP config(s), removes managed skill files (never `.edited` or `.foreign`), and unlinks the CLI
    /// symlink when no clients remain registered.
    @discardableResult
    public func disconnect(
        target: ExternalAgentTarget, scope: ExternalAgentScope = .user, bundledBinaryPath: String? = nil,
        linkDestination: String = ExternalAgentSetup.defaultCLILinkPath, manifestURL: URL? = nil
    ) throws -> ExternalAgentConnectResult {
        let clients = try resolveClients(for: target, scope: scope, installing: false)
        let outcomes = try clients.map { client in
            let removed = try uninstall(client: client, scope: scope)
            return ExternalAgentConnectResult.ClientOutcome(
                client: client, result: removed ? "removed" : "notInstalled",
                configPath: try? configURL(for: client, scope: scope).path)
        }
        let anyRemaining =
            scope == .user && ExternalAgentClient.allCases.contains { status(for: $0, scope: .user).isRegistered }
        let skills =
            scope == .user
            ? try Self.mutateSkills(
                targetIDs: skillTargetIDs(for: clients, includeShared: !anyRemaining),
                homeDirectory: homeDirectory, detectedAgents: nil, manifestURL: manifestURL,
                mode: .uninstall)
            : Self.skillsStatus(homeDirectory: homeDirectory, manifestURL: manifestURL)
        let linkPath = expand(linkDestination)
        let expected = bundledBinaryPath ?? linkPath
        if scope == .user, !anyRemaining, let bundledBinaryPath {
            _ = try removeCLISymlink(from: bundledBinaryPath, at: linkPath)
        }
        return ExternalAgentConnectResult(
            binaryPath: expected, cliLink: cliSymlinkHealth(at: linkPath, expectedTarget: expected),
            clients: outcomes, skills: skills)
    }

    /// Reports CLI symlink health, PATH visibility, socket liveness, MCP registrations, and skill drift.
    public func doctor(
        expectedBinaryPath: String, linkDestination: String = ExternalAgentSetup.defaultCLILinkPath,
        socketURL: URL = OhmUnixMCPServer.defaultSocketURL,
        environmentPath: String? = ProcessInfo.processInfo.environment["PATH"], manifestURL: URL? = nil
    ) -> ExternalAgentDoctorReport {
        let linkPath = expand(linkDestination)
        let linkDir = URL(fileURLWithPath: linkPath).deletingLastPathComponent().standardizedFileURL.path
        let pathDirs = (environmentPath ?? "").split(separator: ":").map {
            URL(fileURLWithPath: expand(String($0))).standardizedFileURL.path
        }
        let socketPath = socketURL.standardizedFileURL.path
        let probe = Self.probeUnixSocket(at: socketPath)
        return ExternalAgentDoctorReport(
            cliLink: cliSymlinkHealth(at: linkPath, expectedTarget: expectedBinaryPath),
            cliOnPath: pathDirs.contains(linkDir), pathDirectories: pathDirs,
            socketPath: socketPath, socketExists: probe.exists, socketReachable: probe.reachable,
            expectedBinaryPath: expand(expectedBinaryPath), clients: detectClients(),
            skills: Self.skillsStatus(homeDirectory: homeDirectory, manifestURL: manifestURL))
    }

    // MARK: - Actions - Copy-Ready Setup

    /// A command a person can paste to add Ohm, or nil when the app has no non-interactive way.
    public static func setupCommand(for client: ExternalAgentClient, binaryPath: String) -> String? {
        let command = ([binaryPath] + serverArguments).map(shellQuote).joined(separator: " ")
        switch client {
        case .claude: return "claude mcp add --scope user \(serverName) -- \(command)"
        case .codex: return "codex mcp add \(serverName) -- \(command)"
        case .cursor:
            let config = OhmJSON.string(["command": binaryPath, "args": serverArguments])
            let encoded =
                Data(config.utf8).base64EncodedString().addingPercentEncoding(withAllowedCharacters: .alphanumerics)
                ?? ""
            return "cursor://anysphere.cursor-deeplink/mcp/install?name=\(serverName)&config=\(encoded)"
        default: return nil
        }
    }

    /// The config fragment to paste by hand (JSON, or TOML for Codex).
    public static func configSnippet(for client: ExternalAgentClient, binaryPath: String) -> String {
        if client == .codex { return codexBlock(binaryPath: binaryPath).trimmingCharacters(in: .newlines) }
        var root: [String: Any] = [:]
        setJSONEntry(&root, client: client, value: jsonEntry(for: client, binaryPath: binaryPath))
        return OhmJSON.prettyString(root, fallback: "")
    }

    public static func shellQuote(_ value: String) -> String {
        !value.isEmpty && value.unicodeScalars.allSatisfy(shellSafeChars.contains)
            ? value : "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: - Actions - CLI Symlink

    public func cliSymlinkStatus(
        at destinationPath: String = ExternalAgentSetup.defaultCLILinkPath, expectedTarget: String
    ) -> CLISymlinkStatus { cliSymlinkHealth(at: destinationPath, expectedTarget: expectedTarget).status }

    /// Distinguishes missing, occupied, live, and broken symlinks (Ohm vs foreign).
    public func cliSymlinkHealth(
        at destinationPath: String = ExternalAgentSetup.defaultCLILinkPath, expectedTarget: String
    ) -> CLISymlinkHealth {
        let path = expand(destinationPath)
        var linkStat = stat()
        guard lstat(path, &linkStat) == 0 else { return .missing }
        guard (linkStat.st_mode & S_IFMT) == S_IFLNK else { return .occupied }
        let target = (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) ?? ""
        let resolved = URL(fileURLWithPath: target, relativeTo: URL(fileURLWithPath: path).deletingLastPathComponent())
            .standardizedFileURL.path
        var targetStat = stat()
        let isBroken = stat(path, &targetStat) != 0
        if resolved == URL(fileURLWithPath: expand(expectedTarget)).standardizedFileURL.path {
            return .linked(target: resolved, isBroken: isBroken)
        }
        return Self.isBundledCLI(resolved)
            ? .linkedElsewhere(target: resolved, isBroken: isBroken) : .foreign(target: resolved, isBroken: isBroken)
    }

    /// Links `destinationPath` (default `~/.local/bin/ohm`) to the bundled CLI, healing stale Ohm links atomically.
    @discardableResult
    public func installCLISymlink(
        from bundledBinaryPath: String, to destinationPath: String = ExternalAgentSetup.defaultCLILinkPath
    ) throws -> CLISymlinkStatus {
        let (path, target) = (expand(destinationPath), expand(bundledBinaryPath))
        switch cliSymlinkHealth(at: path, expectedTarget: bundledBinaryPath) {
        case .linked: return .linked
        case .occupied, .foreign: throw ExternalAgentSetupError.pathOccupied(path)
        case .linkedElsewhere:
            let staged = path + ".\(UUID().uuidString)"
            guard symlink(target, staged) == 0, rename(staged, path) == 0 else {
                let reason = String(cString: strerror(errno))
                unlink(staged)
                throw ExternalAgentSetupError.writeFailed(path: path, reason: reason)
            }
        case .missing:
            do {
                try FileManager.default.createDirectory(
                    at: URL(fileURLWithPath: path).deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: target)
            } catch { throw ExternalAgentSetupError.writeFailed(path: path, reason: error.localizedDescription) }
        }
        return cliSymlinkStatus(at: path, expectedTarget: bundledBinaryPath)
    }

    /// Removes the link when it points at `bundledBinaryPath` or another copy of Ohm.
    @discardableResult
    public func removeCLISymlink(
        from bundledBinaryPath: String, at destinationPath: String = ExternalAgentSetup.defaultCLILinkPath
    ) throws -> Bool {
        let path = expand(destinationPath)
        switch cliSymlinkStatus(at: path, expectedTarget: bundledBinaryPath) {
        case .missing, .occupied, .foreign: return false
        case .linked, .linkedElsewhere:
            guard unlink(path) == 0 else {
                throw ExternalAgentSetupError.writeFailed(path: path, reason: String(cString: strerror(errno)))
            }
            return true
        }
    }

    private static func isBundledCLI(_ path: String) -> Bool {
        let target = URL(fileURLWithPath: path)
        guard target.pathComponents.count >= 4, target.lastPathComponent == "ohm" else { return false }
        let contents = target.deletingLastPathComponent().deletingLastPathComponent()
        let app = contents.deletingLastPathComponent()
        guard contents.lastPathComponent == "Contents", app.pathExtension == "app" else { return false }
        if let info = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist")) {
            return info["CFBundleIdentifier"] as? String == OhmUnixMCPServer.appBundleIdentifier
        }
        let name = app.deletingPathExtension().lastPathComponent
        return name.hasPrefix("Ohm") && !name.dropFirst(3).contains(where: \.isLetter)
    }

    // MARK: - Actions - Managed Skill

    /// Where each target's copy of the Ohm skill stands. Writes nothing.
    public static func skillsStatus(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        detectedAgents: Set<ExternalAgentClient>? = nil, manifestURL: URL? = nil
    ) -> [ManagedSkillTargetStatus] {
        let setup = ExternalAgentSetup(homeDirectory: homeDirectory, searchPaths: [])
        let manifest = (try? setup.readSkillManifest(at: manifestURL)) ?? SkillManifest()
        let detected = detectedAgents ?? detectSkillAgents(homeDirectory: homeDirectory)
        return setup.skillStatuses(
            detected: detected, manifest: manifest, skillSHA256: sha256(Data(agentSkillFile.utf8)))
    }

    /// Writes the Ohm skill to `~/.agents/skills/ohm/SKILL.md` and each detected agent's skills folder.
    @discardableResult
    public static func installSkillsAuto(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        detectedAgents: Set<ExternalAgentClient>? = nil, manifestURL: URL? = nil
    ) throws -> [ManagedSkillTargetStatus] {
        try mutateSkills(
            targetIDs: nil, homeDirectory: homeDirectory, detectedAgents: detectedAgents,
            manifestURL: manifestURL, mode: .install)
    }

    /// Removes Ohm-owned skill files (`.installed` or `.stale` recorded in the manifest).
    @discardableResult
    public static func uninstallSkills(
        targetIDs: Set<String>? = nil,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser, manifestURL: URL? = nil
    ) throws -> [ManagedSkillTargetStatus] {
        try mutateSkills(
            targetIDs: targetIDs, homeDirectory: homeDirectory, detectedAgents: nil,
            manifestURL: manifestURL, mode: .uninstall)
    }

    private static func mutateSkills(
        targetIDs: Set<String>?, homeDirectory: URL, detectedAgents: Set<ExternalAgentClient>?,
        manifestURL: URL?, mode: SkillMutation
    ) throws -> [ManagedSkillTargetStatus] {
        let setup = ExternalAgentSetup(homeDirectory: homeDirectory, searchPaths: [])
        let saved = try setup.readSkillManifest(at: manifestURL)
        var manifest = saved
        let skill = Data(agentSkillFile.utf8)
        let hash = sha256(skill)
        let detected = detectedAgents ?? detectSkillAgents(homeDirectory: homeDirectory)
        var failure: Error?
        for target in skillTargets where targetIDs?.contains(target.id) ?? true {
            let destination = target.pathComponents.reduce(setup.homeDirectory) { $0.appendingPathComponent($1) }
            let entry = manifest.skills[target.id].flatMap { $0.path == destination.path ? $0 : nil }
            if mode.removes {
                guard entry != nil else { continue }
            } else if let client = target.client, !detected.contains(client) {
                continue
            }
            let state = setup.skillState(
                components: target.pathComponents, writtenSHA256: entry?.sha256, skillSHA256: hash)
            guard mode.allowed.contains(state) else { continue }
            do {
                if mode.removes {
                    try FileManager.default.removeItem(at: destination)
                    rmdir(destination.deletingLastPathComponent().path)
                    manifest.skills.removeValue(forKey: target.id)
                } else {
                    if state != .installed { try setup.writeAtomically(skill, to: destination, scope: .project) }
                    manifest.skills[target.id] = .init(path: destination.path, sha256: hash)
                }
            } catch { failure = failure ?? error }
        }
        if manifest != saved {
            try setup.writeAtomically(
                manifestEncoder.encode(manifest), to: setup.skillManifestURL(manifestURL), scope: .user)
        }
        if let failure { throw failure }
        return setup.skillStatuses(detected: detected, manifest: manifest, skillSHA256: hash)
    }

    private func skillStatuses(detected: Set<ExternalAgentClient>, manifest: SkillManifest, skillSHA256: String)
        -> [ManagedSkillTargetStatus]
    {
        Self.skillTargets.map { target in
            let destination = target.pathComponents.reduce(homeDirectory) { $0.appendingPathComponent($1) }
            let written = manifest.skills[target.id].flatMap { $0.path == destination.path ? $0.sha256 : nil }
            let state =
                (target.client.map(detected.contains) ?? true)
                ? skillState(components: target.pathComponents, writtenSHA256: written, skillSHA256: skillSHA256)
                : .agentNotDetected
            return ManagedSkillTargetStatus(
                id: target.id, agentName: target.displayName, destinationPath: destination.path, state: state)
        }
    }

    private func skillTargetIDs(for clients: [ExternalAgentClient], includeShared: Bool) -> Set<String> {
        let clientSet = Set(clients)
        var ids = includeShared ? Set(["agents"]) : Set<String>()
        for target in Self.skillTargets where target.client.map(clientSet.contains) == true { ids.insert(target.id) }
        return ids
    }

    private static func detectSkillAgents(homeDirectory: URL) -> Set<ExternalAgentClient> {
        let found = Set(
            HarnessDiscovery.scan(homeDirectory: homeDirectory, checkAuth: false).harnesses.compactMap {
                ExternalAgentClient(argument: $0.providerID)
            })
        let setup = ExternalAgentSetup(homeDirectory: homeDirectory, searchPaths: [])
        return Set(ExternalAgentClient.allCases.filter { found.contains($0) || setup.markerExists(for: $0) })
    }

    private static func sha256(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return String(unsafeUninitializedCapacity: SHA256.byteCount * 2) { out in
            var i = 0
            for byte in digest {
                out[i] = hexDigits[Int(byte >> 4)]
                out[i + 1] = hexDigits[Int(byte & 0x0F)]
                i += 2
            }
            return i
        }
    }

    private func skillManifestURL(_ override: URL?) -> URL {
        override ?? home("Library/Application Support/Ohm/cli-skills-manifest.json")
    }

    private func readSkillManifest(at override: URL?) throws -> SkillManifest {
        let url = skillManifestURL(override)
        guard FileManager.default.fileExists(atPath: url.path) else { return SkillManifest() }
        do { return try Self.manifestDecoder.decode(SkillManifest.self, from: Data(contentsOf: url)) } catch {
            throw ExternalAgentSetupError.unreadableConfig(path: url.path, reason: error.localizedDescription)
        }
    }

    private func skillState(components: [String], writtenSHA256: String?, skillSHA256: String)
        -> ManagedSkillTargetStatus.State
    {
        var url = homeDirectory
        for (index, component) in components.enumerated() {
            url.appendPathComponent(component)
            let isFile = index == components.count - 1
            var st = stat()
            guard lstat(url.path, &st) == 0 else {
                guard errno == ENOENT else { return .foreign }
                return writtenSHA256 != nil ? .removedByUser : (isFile ? .foreign : .notInstalled)
            }
            guard st.st_mode & S_IFMT == (isFile ? S_IFREG : S_IFDIR) else { return .foreign }
        }
        guard let data = try? Data(contentsOf: url) else { return .foreign }
        let found = Self.sha256(data)
        if found == skillSHA256 { return .installed }
        guard let writtenSHA256 else { return .foreign }
        return found == writtenSHA256 ? .stale : .edited
    }

    // MARK: - Actions - Private Helpers

    private func resolveClients(for target: ExternalAgentTarget, scope: ExternalAgentScope, installing: Bool) throws
        -> [ExternalAgentClient]
    {
        switch target {
        case .client(let client):
            guard client.supportedScopes.contains(scope) else {
                throw ExternalAgentSetupError.unsupported(client, scope)
            }
            return [client]
        case .allDetected:
            return detectClients()
                .filter { $0.client.supportedScopes.contains(scope) && (installing ? $0.isDetected : $0.isRegistered) }
                .map(\.client)
        }
    }

    private func snapshotConfigs(for clients: [ExternalAgentClient], scope: ExternalAgentScope, manifestURL: URL?)
        -> [FileSnapshot]
    {
        var urls = clients.flatMap { (try? resolvedTargetURLs(for: $0, scope: scope)) ?? [] }
        if scope == .user { urls.append(skillManifestURL(manifestURL)) }
        let fm = FileManager.default
        return urls.map { url in
            let existed = fm.fileExists(atPath: url.path)
            let data = existed ? (try? Data(contentsOf: url)) : nil
            let permissions =
                existed ? (try? fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue : nil
            return FileSnapshot(url: url, existed: existed, data: data, permissions: permissions)
        }
    }

    private func restoreSnapshots(_ snapshots: [FileSnapshot]) {
        let fm = FileManager.default
        for snapshot in snapshots {
            if snapshot.existed, let data = snapshot.data {
                try? data.write(to: snapshot.url, options: .atomic)
                if let permissions = snapshot.permissions {
                    try? fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: snapshot.url.path)
                }
            } else if !snapshot.existed {
                try? fm.removeItem(at: snapshot.url)
            }
        }
    }

    private static func probeUnixSocket(at path: String) -> (exists: Bool, reachable: Bool) {
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFSOCK else { return (false, false) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return (true, false) }
        defer { close(fd) }
        return (true, UnixSocket.connect(fd, to: path))
    }

    private func home(_ relative: String) -> URL { homeDirectory.appendingPathComponent(relative) }

    private func expand(_ path: String) -> String {
        path.hasPrefix("~/") ? homeDirectory.appendingPathComponent(String(path.dropFirst(2))).path : path
    }

    private func findExecutable(_ name: String) -> String? {
        searchPaths.lazy.map { URL(fileURLWithPath: $0).appendingPathComponent(name).path }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private func markerExists(for client: ExternalAgentClient) -> Bool {
        let fm = FileManager.default
        return client.spec.markers.contains { marker in
            fm.fileExists(atPath: marker.hasPrefix("/") ? marker : home(marker).path)
        }
    }

    private func writeEntry(
        for client: ExternalAgentClient, scope: ExternalAgentScope, at url: URL, binaryPath: String?
    ) throws {
        if client == .codex { return try writeCodexEntry(at: url, binaryPath: binaryPath) }
        try updateJSONConfig(at: url, scope: scope) { root in
            Self.setJSONEntry(
                &root, client: client, value: binaryPath.map { Self.jsonEntry(for: client, binaryPath: $0) })
        }
    }

    /// The registered `ohm` command + arguments, nil when absent; throws when the file exists but can't be parsed.
    func registeredCommand(for client: ExternalAgentClient, at url: URL) throws -> [String]? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        if client == .codex {
            let allLines = Self.lines(try readText(url))
            guard let block = Self.codexBlockRange(in: allLines) else { return nil }
            let body = allLines[block]
            let command = body.lazy.compactMap { line -> String? in
                guard let raw = Self.tomlValue(of: "command", in: line) else { return nil }
                var sub = Substring(raw)
                return Self.tomlStringPrefix(&sub)
            }.first
            let args =
                body.lazy.compactMap { Self.tomlValue(of: "args", in: $0).flatMap(Self.tomlStringArray) }.first ?? []
            return command.map { [$0] + args } ?? []
        }
        let root = try readJSONObject(url)
        guard let entry = (root[client.jsonSectionKey] as? [String: Any])?[Self.serverName] as? [String: Any] else {
            return nil
        }
        if client == .opencode { return (entry["command"] as? [String]) ?? [] }
        if client == .zed, let nested = entry["command"] as? [String: Any] {
            return [(nested["path"] as? String) ?? ""] + ((nested["args"] as? [String]) ?? [])
        }
        return [(entry["command"] as? String) ?? ""] + ((entry["args"] as? [String]) ?? [])
    }

    private static func jsonEntry(for client: ExternalAgentClient, binaryPath: String) -> [String: Any] {
        switch client {
        case .claude: ["type": "stdio", "command": binaryPath, "args": serverArguments]
        case .opencode: ["type": "local", "command": [binaryPath] + serverArguments, "enabled": true]
        default: ["command": binaryPath, "args": serverArguments]
        }
    }

    private static func setJSONEntry(_ root: inout [String: Any], client: ExternalAgentClient, value: [String: Any]?) {
        let key = client.jsonSectionKey
        var servers = (root[key] as? [String: Any]) ?? [:]
        servers[serverName] = value
        root[key] = servers
    }

    private func readText(_ url: URL) throws -> String {
        do { return try String(contentsOf: url, encoding: .utf8) } catch {
            throw ExternalAgentSetupError.unreadableConfig(path: url.path, reason: error.localizedDescription)
        }
    }

    private func readJSONObject(_ url: URL) throws -> [String: Any] {
        let text = try readText(url)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [:] }
        guard let object = OhmJSON.parseObject(text) else {
            throw ExternalAgentSetupError.unreadableConfig(path: url.path, reason: "not a JSON object")
        }
        return object
    }

    private func updateJSONConfig(at url: URL, scope: ExternalAgentScope, _ edit: (inout [String: Any]) -> Void) throws
    {
        var root = FileManager.default.fileExists(atPath: url.path) ? try readJSONObject(url) : [:]
        edit(&root)
        guard JSONSerialization.isValidJSONObject(root) else {
            throw ExternalAgentSetupError.writeFailed(path: url.path, reason: "couldn't encode JSON")
        }
        try writeAtomically(Data((OhmJSON.prettyString(root) + "\n").utf8), to: url, scope: scope)
    }

    /// Atomic replace that keeps the file's permissions (new user-scope files are `0600`, project files `0644`).
    private func writeAtomically(_ data: Data, to url: URL, scope: ExternalAgentScope) throws {
        let fm = FileManager.default
        let permissions =
            (try? fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
            ?? (scope == .user ? 0o600 : 0o644)
        do {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            try fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
        } catch { throw ExternalAgentSetupError.writeFailed(path: url.path, reason: error.localizedDescription) }
    }

    // MARK: - Actions - Codex TOML

    private static func codexBlock(binaryPath: String) -> String {
        let args = serverArguments.map(tomlQuote).joined(separator: ", ")
        return "[mcp_servers.\(serverName)]\ncommand = \(tomlQuote(binaryPath))\nargs = [\(args)]\n"
    }

    /// Replaces (or with nil removes) the `[mcp_servers.ohm]` table and its subtables, leaving the rest byte-for-byte.
    private func writeCodexEntry(at url: URL, binaryPath: String?) throws {
        var lines = Self.lines(FileManager.default.fileExists(atPath: url.path) ? try readText(url) : "")
        if lines.last == "" { lines.removeLast() }
        let block = Self.codexBlockRange(in: lines)
        if block == nil, Self.hasInlineCodexEntry(lines) {
            throw ExternalAgentSetupError.unreadableConfig(
                path: url.path, reason: "Ohm is defined inline under [mcp_servers]; edit that entry by hand")
        }
        var replacement = binaryPath.map { Array(Self.lines(Self.codexBlock(binaryPath: $0)).dropLast()) } ?? []
        if let block {
            if !replacement.isEmpty, block.upperBound < lines.count, !Self.trim(lines[block.upperBound]).isEmpty {
                replacement.append("")
            }
            lines.replaceSubrange(block, with: replacement)
        } else if !replacement.isEmpty {
            if let last = lines.last, !Self.trim(last).isEmpty { lines.append("") }
            lines += replacement
        }
        while let last = lines.last, Self.trim(last).isEmpty { lines.removeLast() }
        try writeAtomically(Data((lines.joined(separator: "\n") + "\n").utf8), to: url, scope: .user)
    }

    private static func lines(_ text: String) -> [String] { text.components(separatedBy: "\n") }
    private static func trim(_ text: some StringProtocol) -> String { text.trimmingCharacters(in: .whitespaces) }

    private static func tableName(_ line: String) -> String? {
        let trimmed = trim(line)
        guard trimmed.hasPrefix("["), !trimmed.hasPrefix("[["), let close = trimmed.firstIndex(of: "]") else {
            return nil
        }
        return trimmed[trimmed.index(after: trimmed.startIndex)..<close]
            .replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: " ", with: "")
    }

    /// Lines of `[mcp_servers.ohm]` plus its `[mcp_servers.ohm.*]` subtables and trailing blank lines.
    static func codexBlockRange(in lines: [String]) -> Range<Int>? {
        let name = "mcp_servers.\(serverName)"
        guard let start = lines.firstIndex(where: { tableName($0) == name }) else { return nil }
        var end = start + 1
        while end < lines.count {
            if trim(lines[end]).hasPrefix("[[") { break }
            if let table = tableName(lines[end]), !table.hasPrefix(name + ".") { break }
            end += 1
        }
        while end > start + 1 {
            let trimmed = trim(lines[end - 1])
            guard trimmed.isEmpty || trimmed.hasPrefix("#") else { break }
            end -= 1
        }
        return start..<end
    }

    private static func hasInlineCodexEntry(_ lines: [String]) -> Bool {
        var inServersTable = false
        for line in lines {
            if let table = tableName(line) {
                inServersTable = table == "mcp_servers"
                continue
            }
            let key = trim(line).replacingOccurrences(of: "\"", with: "")
            if key.hasPrefix("mcp_servers.\(serverName)")
                || (inServersTable
                    && (key.hasPrefix("\(serverName) ") || key.hasPrefix("\(serverName)=")
                        || key.hasPrefix("\(serverName).")))
            {
                return true
            }
        }
        return false
    }

    private static func tomlValue(of key: String, in line: String) -> String? {
        let trimmed = trim(line)
        guard trimmed.hasPrefix(key), let eq = trimmed.firstIndex(of: "="), trim(trimmed[..<eq]) == key else {
            return nil
        }
        return trim(trimmed[trimmed.index(after: eq)...])
    }

    private static func tomlQuote(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private static func tomlStringPrefix(_ text: inout Substring) -> String? {
        guard let quote = text.first, quote == "\"" || quote == "'" else { return nil }
        var out = ""
        var index = text.index(after: text.startIndex)
        while index < text.endIndex {
            let ch = text[index]
            if ch == quote {
                text = text[text.index(after: index)...]
                return out
            }
            if quote == "\"", ch == "\\", text.index(after: index) < text.endIndex {
                index = text.index(after: index)
                let escaped = text[index]
                out.append(escaped == "n" ? "\n" : escaped == "t" ? "\t" : escaped)
            } else {
                out.append(ch)
            }
            index = text.index(after: index)
        }
        return nil
    }

    private static func tomlStringArray(_ raw: String) -> [String]? {
        var text = Substring(trim(raw))
        guard text.first == "[" else { return nil }
        text = text.dropFirst()
        var items: [String] = []
        while true {
            text = text.drop { $0 == " " || $0 == "," || $0 == "\t" }
            if text.first == "]" { return items }
            guard let item = tomlStringPrefix(&text) else { return nil }
            items.append(item)
        }
    }
}
