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
    case pi
    case windsurf
    case zed

    // MARK: - Variables

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .cursor: "Cursor"
        case .opencode: "OpenCode"
        case .antigravity: "Antigravity"
        case .pi: "Pi"
        case .windsurf: "Windsurf"
        case .zed: "Zed"
        }
    }

    var executableNames: [String] {
        switch self {
        case .claude: ["claude"]
        case .codex: ["codex"]
        case .cursor: ["cursor-agent", "cursor"]
        case .opencode: ["opencode"]
        case .antigravity: ["agy", "antigravity"]
        case .pi: ["pi"]
        case .windsurf: ["windsurf"]
        case .zed: ["zed"]
        }
    }

    /// Scopes Ohm can write for this client.
    public var supportedScopes: [ExternalAgentScope] {
        switch self {
        case .claude, .cursor, .opencode, .pi: [.user, .project]
        case .codex, .antigravity, .windsurf, .zed: [.user]
        }
    }

    public var supportsInstall: Bool { !supportedScopes.isEmpty }

    var jsonSectionKey: String {
        switch self {
        case .opencode: "mcp"
        case .zed: "context_servers"
        default: "mcpServers"
        }
    }

    // MARK: - Initializers

    /// Accepts `claude`, `claude-code`, `cursor`, `agy`, `pi`, `windsurf`, `zed`, ... (case-insensitive).
    public init?(argument: String) {
        let lower = argument.lowercased()
        let slug: (Self) -> String = { $0.displayName.lowercased().replacingOccurrences(of: " ", with: "-") }
        guard
            let match = Self(rawValue: lower)
                ?? Self.allCases.first(where: { $0.executableNames.contains(lower) || lower == slug($0) })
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
    /// The app looks installed (its CLI or config directory exists).
    public let isDetected: Bool
    public let executablePath: String?
    /// Where Ohm's entry lives (or would be written) for the requested scope.
    public let configPath: String?
    /// Ohm is registered in that config.
    public let isRegistered: Bool
    /// The registered command and arguments, e.g. `/Users/me/.local/bin/ohm` + `["mcp"]`.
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
    /// A symlink to another copy of Ohm, such as an older install; installing repoints it.
    case linkedElsewhere(String)
    /// A symlink to something that isn't Ohm, left untouched.
    case foreign(String)
    /// A regular file or directory that isn't ours, left untouched.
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
        /// Holds the current skill.
        case installed
        /// Holds an older skill Ohm wrote; installing updates it.
        case stale
        /// Ohm wrote it and the person changed it; never overwritten.
        case edited
        /// Something Ohm didn't write is there: the person's own folder or file, or a symlink. Never touched.
        case foreign
        /// Ohm wrote it and the person deleted it; never reinstalled automatically.
        case removedByUser
        case notInstalled
        case agentNotDetected

        public var isOutdated: Bool { self == .stale }
        public var isMissing: Bool { self == .notInstalled }
    }

    /// The target ID (`agents`, or the agent's `ExternalAgentClient` raw value).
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

    /// The Ohm skill as the `SKILL.md` a coding agent loads from its own skills folder.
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
        let configURL = try? configURL(for: client, scope: scope)
        var registered = configURL.flatMap { try? registeredCommand(for: client, at: $0) } ?? nil
        if registered == nil, client == .antigravity, scope == .user {
            registered = (try? registeredCommand(for: .antigravity, at: legacyAntigravityConfigURL)) ?? nil
        }
        return ExternalAgentClientStatus(
            client: client, displayName: client.displayName,
            isDetected: executable != nil || markerExists(for: client),
            executablePath: executable, configPath: configURL?.path,
            isRegistered: registered != nil, registeredCommand: registered)
    }

    public func configURL(for client: ExternalAgentClient, scope: ExternalAgentScope) throws -> URL {
        guard client.supportedScopes.contains(scope) else { throw ExternalAgentSetupError.unsupported(client, scope) }
        switch (client, scope) {
        case (.claude, .user): return home(".claude.json")
        case (.claude, .project): return projectDirectory.appendingPathComponent(".mcp.json")
        case (.codex, .user): return home(".codex/config.toml")
        case (.cursor, .user): return home(".cursor/mcp.json")
        case (.cursor, .project): return projectDirectory.appendingPathComponent(".cursor/mcp.json")
        case (.opencode, .user): return home(".config/opencode/opencode.json")
        case (.opencode, .project): return projectDirectory.appendingPathComponent("opencode.json")
        case (.antigravity, .user): return home(".gemini/config/mcp_config.json")
        case (.pi, .user): return home(".pi/agent/mcp.json")
        case (.pi, .project): return projectDirectory.appendingPathComponent(".pi/mcp.json")
        case (.windsurf, .user): return home(".codeium/windsurf/mcp_config.json")
        case (.zed, .user): return home(".config/zed/settings.json")
        case (.codex, .project), (.antigravity, .project), (.windsurf, .project), (.zed, .project):
            throw ExternalAgentSetupError.unsupported(client, scope)
        }
    }

    private var legacyAntigravityConfigURL: URL { home(".gemini/antigravity/mcp_config.json") }

    // MARK: - Actions - Install / Uninstall

    /// Registers `<binaryPath> mcp` as the `ohm` server, replacing a stale entry and keeping everything else.
    @discardableResult
    public func install(client: ExternalAgentClient, scope: ExternalAgentScope = .user, binaryPath: String) throws
        -> ExternalAgentInstallResult
    {
        let expected = [binaryPath] + Self.serverArguments
        let url = try configURL(for: client, scope: scope).resolvingSymlinksInPath()
        let existing = try registeredCommand(for: client, at: url)
        var changedLegacy = false
        if client == .antigravity, scope == .user {
            let legacy = legacyAntigravityConfigURL.resolvingSymlinksInPath()
            if FileManager.default.fileExists(atPath: legacy.path),
                try registeredCommand(for: .antigravity, at: legacy) != expected
            {
                try writeEntry(for: .antigravity, scope: .user, at: legacy, binaryPath: binaryPath)
                changedLegacy = true
            }
        }
        if existing == expected { return changedLegacy ? .updated : .alreadyInstalled }
        try writeEntry(for: client, scope: scope, at: url, binaryPath: binaryPath)
        return existing == nil ? .installed : .updated
    }

    /// Removes the `ohm` entry; returns false when there was none.
    @discardableResult
    public func uninstall(client: ExternalAgentClient, scope: ExternalAgentScope = .user) throws -> Bool {
        let url = try configURL(for: client, scope: scope).resolvingSymlinksInPath()
        var removed = false
        if try registeredCommand(for: client, at: url) != nil {
            try writeEntry(for: client, scope: scope, at: url, binaryPath: nil)
            removed = true
        }
        if client == .antigravity, scope == .user {
            let legacy = legacyAntigravityConfigURL.resolvingSymlinksInPath()
            if FileManager.default.fileExists(atPath: legacy.path),
                try registeredCommand(for: .antigravity, at: legacy) != nil
            {
                try writeEntry(for: .antigravity, scope: .user, at: legacy, binaryPath: nil)
                removed = true
            }
        }
        return removed
    }

    // MARK: - Actions - Unified Connect / Disconnect / Doctor

    /// Links the CLI (for user scope), writes MCP config(s), and installs `SKILL.md` in one rollback-safe operation.
    @discardableResult
    public func connect(
        target: ExternalAgentTarget, scope: ExternalAgentScope = .user, bundledBinaryPath: String,
        linkDestination: String = ExternalAgentSetup.defaultCLILinkPath, manifestURL: URL? = nil
    ) throws -> ExternalAgentConnectResult {
        let clients = try resolveClients(for: target, scope: scope, installing: true)
        let resolvedBinary: String
        let linkPath = expand(linkDestination)
        let previousLink = cliSymlinkHealth(at: linkPath, expectedTarget: bundledBinaryPath)
        if scope == .user {
            let status = try installCLISymlink(from: bundledBinaryPath, to: linkPath)
            resolvedBinary = status == .linked ? linkPath : expand(bundledBinaryPath)
        } else {
            resolvedBinary = expand(bundledBinaryPath)
        }

        let snapshots = snapshotConfigs(for: clients, scope: scope, manifestURL: manifestURL)
        do {
            let outcomes = try clients.map { client -> ExternalAgentConnectResult.ClientOutcome in
                let result = try install(client: client, scope: scope, binaryPath: resolvedBinary)
                let path = try? configURL(for: client, scope: scope).path
                return .init(client: client, result: result.rawValue, configPath: path)
            }
            let skills: [ManagedSkillTargetStatus]
            if scope == .user, !clients.isEmpty {
                let ids = skillTargetIDs(for: clients, includeShared: true)
                skills = try Self.installSkills(
                    targetIDs: ids, allowReinstallRemoved: true, homeDirectory: homeDirectory,
                    detectedAgents: Set(clients), manifestURL: manifestURL)
            } else {
                skills = Self.skillsStatus(homeDirectory: homeDirectory, manifestURL: manifestURL)
            }
            return ExternalAgentConnectResult(
                binaryPath: resolvedBinary,
                cliLink: cliSymlinkHealth(at: linkPath, expectedTarget: bundledBinaryPath),
                clients: outcomes, skills: skills)
        } catch {
            restoreSnapshots(snapshots)
            if scope == .user, previousLink == .missing {
                _ = try? removeCLISymlink(from: bundledBinaryPath, at: linkPath)
            } else if scope == .user, case .linkedElsewhere(let oldTarget, _) = previousLink {
                _ = try? installCLISymlink(from: oldTarget, to: linkPath)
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
        let outcomes = try clients.map { client -> ExternalAgentConnectResult.ClientOutcome in
            let removed = try uninstall(client: client, scope: scope)
            let path = try? configURL(for: client, scope: scope).path
            return .init(client: client, result: removed ? "removed" : "notInstalled", configPath: path)
        }
        let anyRemaining =
            scope == .user && ExternalAgentClient.allCases.contains { status(for: $0, scope: .user).isRegistered }
        let skills: [ManagedSkillTargetStatus]
        if scope == .user {
            let ids = skillTargetIDs(for: clients, includeShared: !anyRemaining)
            skills = try Self.uninstallSkills(
                targetIDs: ids, homeDirectory: homeDirectory, manifestURL: manifestURL)
        } else {
            skills = Self.skillsStatus(homeDirectory: homeDirectory, manifestURL: manifestURL)
        }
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
        let socketProbe = Self.probeUnixSocket(at: socketPath)
        return ExternalAgentDoctorReport(
            cliLink: cliSymlinkHealth(at: linkPath, expectedTarget: expectedBinaryPath),
            cliOnPath: pathDirs.contains(linkDir), pathDirectories: pathDirs,
            socketPath: socketPath, socketExists: socketProbe.exists, socketReachable: socketProbe.reachable,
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
        case .opencode, .antigravity, .pi, .windsurf, .zed: return nil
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
        if !value.isEmpty, value.unicodeScalars.allSatisfy(shellSafeChars.contains) { return value }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: - Actions - CLI Symlink

    public func cliSymlinkStatus(
        at destinationPath: String = ExternalAgentSetup.defaultCLILinkPath, expectedTarget: String
    ) -> CLISymlinkStatus {
        cliSymlinkHealth(at: destinationPath, expectedTarget: expectedTarget).status
    }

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

    /// Links `destinationPath` (default `~/.local/bin/ohm`) to the bundled CLI. Atomically heals broken or stale
    /// links to another copy of Ohm, and throws `pathOccupied` for a real file or a link to anything else.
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

    /// Removes the link when it points at `bundledBinaryPath` or another copy of Ohm; returns false and leaves
    /// anything else alone.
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

    /// Whether `path` is the `ohm` tool inside an Ohm app (`Ohm.app/Contents/Helpers/ohm`). A deleted app leaves only
    /// its name to go by.
    private static func isBundledCLI(_ path: String) -> Bool {
        let target = URL(fileURLWithPath: path)
        let components = target.pathComponents
        guard components.count >= 4, target.lastPathComponent == "ohm" else { return false }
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
    /// Everything else is left untouched: edited and deleted copies, user-owned `ohm` folders, and symlinks.
    @discardableResult
    public static func installSkillsAuto(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        detectedAgents: Set<ExternalAgentClient>? = nil, manifestURL: URL? = nil
    ) throws -> [ManagedSkillTargetStatus] {
        try installSkills(
            targetIDs: nil, allowReinstallRemoved: false, homeDirectory: homeDirectory,
            detectedAgents: detectedAgents, manifestURL: manifestURL)
    }

    /// Removes Ohm-owned skill files (`.installed` or `.stale` recorded in the manifest). Never deletes `.edited`,
    /// `.foreign`, or unrecorded files.
    @discardableResult
    public static func uninstallSkills(
        targetIDs: Set<String>? = nil,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser, manifestURL: URL? = nil
    ) throws -> [ManagedSkillTargetStatus] {
        let setup = ExternalAgentSetup(homeDirectory: homeDirectory, searchPaths: [])
        let saved = try setup.readSkillManifest(at: manifestURL)
        var manifest = saved
        let hash = sha256(Data(agentSkillFile.utf8))
        let detected = detectSkillAgents(homeDirectory: homeDirectory)
        var failure: Error?
        for target in skillTargets where targetIDs?.contains(target.id) ?? true {
            let destination = target.pathComponents.reduce(setup.homeDirectory) { $0.appendingPathComponent($1) }
            guard let entry = manifest.skills[target.id], entry.path == destination.path else { continue }
            let state = setup.skillState(
                components: target.pathComponents, writtenSHA256: entry.sha256, skillSHA256: hash)
            guard state == .installed || state == .stale else { continue }
            do {
                try FileManager.default.removeItem(at: destination)
                rmdir(destination.deletingLastPathComponent().path)
                manifest.skills.removeValue(forKey: target.id)
            } catch { failure = failure ?? error }
        }
        if manifest != saved {
            try setup.writeAtomically(
                manifestEncoder.encode(manifest), to: setup.skillManifestURL(manifestURL), scope: .user)
        }
        if let failure { throw failure }
        return setup.skillStatuses(detected: detected, manifest: manifest, skillSHA256: hash)
    }

    private static func installSkills(
        targetIDs: Set<String>?, allowReinstallRemoved: Bool, homeDirectory: URL,
        detectedAgents: Set<ExternalAgentClient>?, manifestURL: URL?
    ) throws -> [ManagedSkillTargetStatus] {
        let setup = ExternalAgentSetup(homeDirectory: homeDirectory, searchPaths: [])
        let saved = try setup.readSkillManifest(at: manifestURL)
        var manifest = saved
        let detected = detectedAgents ?? detectSkillAgents(homeDirectory: homeDirectory)
        let skill = Data(agentSkillFile.utf8)
        let hash = sha256(skill)
        var allowed: Set<ManagedSkillTargetStatus.State> = [.notInstalled, .stale, .installed]
        if allowReinstallRemoved { allowed.insert(.removedByUser) }
        var failure: Error?
        for status in setup.skillStatuses(detected: detected, manifest: manifest, skillSHA256: hash) {
            guard targetIDs?.contains(status.id) ?? true, allowed.contains(status.state) else { continue }
            do {
                if status.state != .installed {
                    try setup.writeAtomically(skill, to: URL(fileURLWithPath: status.destinationPath), scope: .project)
                }
                manifest.skills[status.id] = .init(path: status.destinationPath, sha256: hash)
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
        var ids = includeShared ? Set(["agents"]) : Set<String>()
        let clientSet = Set(clients)
        for target in Self.skillTargets where target.client.map(clientSet.contains) == true { ids.insert(target.id) }
        return ids
    }

    private static func detectSkillAgents(homeDirectory: URL) -> Set<ExternalAgentClient> {
        let found = Set(
            HarnessDiscovery.scan(homeDirectory: homeDirectory, checkAuth: false).harnesses.map(\.providerID))
        let setup = ExternalAgentSetup(homeDirectory: homeDirectory, searchPaths: [])
        return Set(ExternalAgentClient.allCases.filter { found.contains($0.rawValue) || setup.markerExists(for: $0) })
    }

    private static func sha256(_ data: Data) -> String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(SHA256.byteCount * 2)
        for byte in SHA256.hash(data: data) {
            bytes.append(hexDigits[Int(byte >> 4)])
            bytes.append(hexDigits[Int(byte & 0x0F)])
        }
        return String(decoding: bytes, as: UTF8.self)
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
                if writtenSHA256 != nil { return .removedByUser }
                // An `ohm` folder without our file is the person's own.
                return isFile ? .foreign : .notInstalled
            }
            // A symlink anywhere on the way leads into a folder the person manages elsewhere.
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
                .filter {
                    $0.client.supportedScopes.contains(scope) && (installing ? $0.isDetected : $0.isRegistered)
                }
                .map(\.client)
        }
    }

    private func snapshotConfigs(for clients: [ExternalAgentClient], scope: ExternalAgentScope, manifestURL: URL?)
        -> [FileSnapshot]
    {
        var urls: [URL] = []
        for client in clients {
            if let url = try? configURL(for: client, scope: scope).resolvingSymlinksInPath() { urls.append(url) }
            if client == .antigravity, scope == .user {
                urls.append(legacyAntigravityConfigURL.resolvingSymlinksInPath())
            }
        }
        if scope == .user { urls.append(skillManifestURL(manifestURL)) }
        let fm = FileManager.default
        return urls.map { url in
            let existed = fm.fileExists(atPath: url.path)
            let data = existed ? (try? Data(contentsOf: url)) : nil
            let permissions =
                existed
                ? (try? fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue : nil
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
        var addr = sockaddr_un()
        let utf8 = Array(path.utf8)
        guard utf8.count < MemoryLayout.size(ofValue: addr.sun_path) else { return (true, false) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return (true, false) }
        defer { close(fd) }
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (index, byte) in utf8.enumerated() { raw[index] = byte }
            raw[utf8.count] = 0
        }
        let len = socklen_t(MemoryLayout<sockaddr_un>.size)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, len) }
        }
        return (true, rc == 0)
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
        let markers: [String] =
            switch client {
            case .claude: [home(".claude").path]
            case .codex: [home(".codex").path]
            case .cursor: [home(".cursor").path, "/Applications/Cursor.app"]
            case .opencode: [home(".config/opencode").path]
            case .antigravity:
                [home(".gemini/config").path, home(".gemini/antigravity").path, "/Applications/Antigravity.app"]
            case .pi: [home(".pi/agent").path, home(".pi").path]
            case .windsurf: [home(".codeium/windsurf").path, "/Applications/Windsurf.app"]
            case .zed: [home(".config/zed").path, "/Applications/Zed.app"]
            }
        return markers.contains { FileManager.default.fileExists(atPath: $0) }
    }

    private func writeEntry(
        for client: ExternalAgentClient, scope: ExternalAgentScope, at url: URL, binaryPath: String?
    ) throws {
        if client == .codex {
            try writeCodexEntry(at: url, binaryPath: binaryPath)
            return
        }
        try updateJSONConfig(at: url, scope: scope) { root in
            let entry = binaryPath.map { Self.jsonEntry(for: client, binaryPath: $0) }
            Self.setJSONEntry(&root, client: client, value: entry)
        }
    }

    /// The registered `ohm` command + arguments, nil when absent; throws when the file exists but can't be parsed.
    func registeredCommand(for client: ExternalAgentClient, at url: URL) throws -> [String]? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        if client == .codex {
            let allLines = Self.lines(try readText(url))
            guard let block = Self.codexBlockRange(in: allLines) else { return nil }
            let body = allLines[block]
            let command = body.lazy.compactMap { Self.tomlValue(of: "command", in: $0).flatMap(Self.tomlString) }.first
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
            .replacingOccurrences(of: "\"", with: "")
            .replacingOccurrences(of: " ", with: "")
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
        // Blank lines and comments just above the next table belong to it.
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

    /// A basic `"..."` or literal `'...'` TOML string at the start of `raw`.
    private static func tomlString(_ raw: String) -> String? {
        var scalars = Substring(raw)
        return tomlStringPrefix(&scalars)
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
