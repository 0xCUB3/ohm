import CryptoKit
import Darwin
import Foundation
import OhmMemory

/// AI apps that can use Ohm as an MCP server. All config formats and command strings live here so `Apps/` code
/// only calls these APIs.
public enum ExternalAgentClient: String, CaseIterable, Sendable, Codable, Identifiable {
    case claude
    case codex
    case cursor
    case opencode
    case antigravity = "agy"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .cursor: "Cursor"
        case .opencode: "OpenCode"
        case .antigravity: "Antigravity"
        }
    }

    var executableNames: [String] {
        switch self {
        case .claude: ["claude"]
        case .codex: ["codex"]
        case .cursor: ["cursor-agent", "cursor"]
        case .opencode: ["opencode"]
        case .antigravity: ["agy", "antigravity"]
        }
    }

    /// Scopes Ohm can write; Antigravity is detected only.
    public var supportedScopes: [ExternalAgentScope] {
        switch self {
        case .claude, .cursor, .opencode: [.user, .project]
        case .codex: [.user]
        case .antigravity: []
        }
    }

    public var supportsInstall: Bool { !supportedScopes.isEmpty }

    /// Accepts `claude`, `claude-code`, `cursor`, `agy`, ... (case-insensitive).
    public init?(argument: String) {
        let lower = argument.lowercased()
        if let match = Self(rawValue: lower) {
            self = match
        } else if let match = Self.allCases.first(where: {
            $0.executableNames.contains(lower)
                || lower == $0.displayName.lowercased().replacingOccurrences(of: " ", with: "-")
        }) {
            self = match
        } else {
            return nil
        }
    }
}

public enum ExternalAgentScope: String, CaseIterable, Sendable, Codable {
    /// The app's per-user config (`~/.claude.json`, `~/.codex/config.toml`, `~/.cursor/mcp.json`, ...).
    case user
    /// The current project's config (`.mcp.json`, `.cursor/mcp.json`, `opencode.json`).
    case project
}

public struct ExternalAgentClientStatus: Sendable, Equatable, Codable, Identifiable {
    public var id: ExternalAgentClient { client }
    public let client: ExternalAgentClient
    public let displayName: String
    /// The app looks installed (its CLI or config directory exists).
    public let isDetected: Bool
    public let executablePath: String?
    /// Where Ohm's entry lives (or would be written) for the user scope; nil for detect-only apps.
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
        /// Ohm wrote it and the person deleted it; never reinstalled.
        case removedByUser
        case notInstalled
        case agentNotDetected
    }

    /// The agent's `ExternalAgentClient` raw value.
    public let id: String
    public let agentName: String
    public let destinationPath: String
    public let state: State

    public init(id: String, agentName: String, destinationPath: String, state: State) {
        self.id = id
        self.agentName = agentName
        self.destinationPath = destinationPath
        self.state = state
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
        case .writeFailed(let path, let reason):
            "Couldn't write \(path) (\(reason))."
        case .pathOccupied(let path):
            "\(path) already exists and isn't a link to Ohm; move it away first."
        }
    }
}

/// Detects AI apps and registers `<binary> mcp` with them idempotently. The entry never carries `--socket` or
/// `--nonce`: the bridge finds Ohm's default socket and reads the `0600` key file itself.
public struct ExternalAgentSetup: Sendable {
    public static let serverName = "ohm"
    public static let serverArguments = ["mcp"]
    public static let defaultCLILinkPath = "~/.local/bin/ohm"

    public var homeDirectory: URL
    public var projectDirectory: URL
    public var searchPaths: [String]

    /// Pass temp directories in tests; real configs are only touched with the defaults.
    public init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        projectDirectory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true),
        searchPaths: [String]? = nil
    ) {
        self.homeDirectory = homeDirectory.standardizedFileURL
        self.projectDirectory = projectDirectory.standardizedFileURL
        let home = homeDirectory.path
        let environmentPaths = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(
            String.init)
        // GUI apps get a bare PATH, so look where these CLIs usually install too.
        let wellKnown = [
            "\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.claude/local", "\(home)/.bun/bin",
            "\(home)/.npm-global/bin", "\(home)/.cursor/bin", "\(home)/.opencode/bin", "\(home)/.antigravity/bin",
        ]
        var seen = Set<String>()
        self.searchPaths = searchPaths ?? (environmentPaths + wellKnown).filter { seen.insert($0).inserted }
    }

    // MARK: - Detection

    public func detectClients() -> [ExternalAgentClientStatus] {
        ExternalAgentClient.allCases.map { status(for: $0) }
    }

    public func status(for client: ExternalAgentClient, scope: ExternalAgentScope = .user) -> ExternalAgentClientStatus
    {
        let executable = client.executableNames.lazy.compactMap { findExecutable($0) }.first
        let configURL = try? configURL(for: client, scope: scope)
        let readURL = configURL ?? (client == .antigravity ? home(".gemini/antigravity/mcp_config.json") : nil)
        let registered = readURL.flatMap { try? registeredCommand(for: client, at: $0) } ?? nil
        return ExternalAgentClientStatus(
            client: client,
            displayName: client.displayName,
            isDetected: executable != nil || markerExists(for: client),
            executablePath: executable,
            configPath: configURL?.path,
            isRegistered: registered != nil,
            registeredCommand: registered
        )
    }

    public func configURL(for client: ExternalAgentClient, scope: ExternalAgentScope) throws -> URL {
        guard client.supportedScopes.contains(scope) else { throw ExternalAgentSetupError.unsupported(client, scope) }
        switch (client, scope) {
        case (.claude, .user): return home(".claude.json")
        case (.claude, .project): return projectDirectory.appendingPathComponent(".mcp.json")
        case (.codex, _): return home(".codex/config.toml")
        case (.cursor, .user): return home(".cursor/mcp.json")
        case (.cursor, .project): return projectDirectory.appendingPathComponent(".cursor/mcp.json")
        case (.opencode, .user): return home(".config/opencode/opencode.json")
        case (.opencode, .project): return projectDirectory.appendingPathComponent("opencode.json")
        case (.antigravity, _): throw ExternalAgentSetupError.unsupported(client, scope)
        }
    }

    // MARK: - Install / Uninstall

    /// Registers `<binaryPath> mcp` as the `ohm` server, replacing a stale entry and keeping everything else.
    @discardableResult
    public func install(client: ExternalAgentClient, scope: ExternalAgentScope = .user, binaryPath: String) throws
        -> ExternalAgentInstallResult
    {
        let url = try configURL(for: client, scope: scope).resolvingSymlinksInPath()
        let desired = [binaryPath] + Self.serverArguments
        let existing = try registeredCommand(for: client, at: url)
        if existing == desired { return .alreadyInstalled }
        if client == .codex {
            try writeCodexEntry(at: url, binaryPath: binaryPath)
        } else {
            try updateJSONConfig(at: url, scope: scope) { root in
                Self.setJSONEntry(&root, client: client, value: Self.jsonEntry(for: client, binaryPath: binaryPath))
            }
        }
        return existing == nil ? .installed : .updated
    }

    /// Removes the `ohm` entry; returns false when there was none.
    @discardableResult
    public func uninstall(client: ExternalAgentClient, scope: ExternalAgentScope = .user) throws -> Bool {
        let url = try configURL(for: client, scope: scope).resolvingSymlinksInPath()
        guard try registeredCommand(for: client, at: url) != nil else { return false }
        if client == .codex {
            try writeCodexEntry(at: url, binaryPath: nil)
        } else {
            try updateJSONConfig(at: url, scope: scope) { root in
                Self.setJSONEntry(&root, client: client, value: nil)
            }
        }
        return true
    }

    // MARK: - Copy-Ready Setup

    /// A command a person can paste to add Ohm, or nil when the app has no non-interactive way.
    public static func setupCommand(for client: ExternalAgentClient, binaryPath: String) -> String? {
        let command = ([binaryPath] + serverArguments).map(shellQuote).joined(separator: " ")
        switch client {
        case .claude:
            return "claude mcp add --scope user \(serverName) -- \(command)"
        case .codex:
            return "codex mcp add \(serverName) -- \(command)"
        case .cursor:
            let config = OhmJSON.string(["command": binaryPath, "args": serverArguments])
            let encoded =
                Data(config.utf8).base64EncodedString()
                .addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
            return "cursor://anysphere.cursor-deeplink/mcp/install?name=\(serverName)&config=\(encoded)"
        case .opencode, .antigravity:
            return nil
        }
    }

    /// The config fragment to paste by hand (JSON, or TOML for Codex).
    public static func configSnippet(for client: ExternalAgentClient, binaryPath: String) -> String {
        if client == .codex {
            return codexBlock(binaryPath: binaryPath).trimmingCharacters(in: .newlines)
        }
        var root: [String: Any] = [:]
        setJSONEntry(&root, client: client, value: jsonEntry(for: client, binaryPath: binaryPath))
        let data =
            (try? JSONSerialization.data(
                withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    public static func shellQuote(_ value: String) -> String {
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "/._-:=@+"))
        if !value.isEmpty && value.unicodeScalars.allSatisfy({ safe.contains($0) }) {
            return value
        }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: - CLI Symlink

    public func cliSymlinkStatus(
        at destinationPath: String = ExternalAgentSetup.defaultCLILinkPath, expectedTarget: String
    ) -> CLISymlinkStatus {
        let path = expand(destinationPath)
        var st = stat()
        guard lstat(path, &st) == 0 else { return .missing }
        guard (st.st_mode & S_IFMT) == S_IFLNK else { return .occupied }
        let target = (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) ?? ""
        let resolved = URL(fileURLWithPath: target, relativeTo: URL(fileURLWithPath: path).deletingLastPathComponent())
            .standardizedFileURL.path
        if resolved == URL(fileURLWithPath: expand(expectedTarget)).standardizedFileURL.path { return .linked }
        return Self.isBundledCLI(resolved) ? .linkedElsewhere(resolved) : .foreign(resolved)
    }

    /// Links `destinationPath` (default `~/.local/bin/ohm`) to the bundled CLI. Repoints a link to another copy of
    /// Ohm in one step, and throws `pathOccupied` for a real file or a link to anything else.
    @discardableResult
    public func installCLISymlink(
        from bundledBinaryPath: String,
        to destinationPath: String = ExternalAgentSetup.defaultCLILinkPath
    ) throws -> CLISymlinkStatus {
        let path = expand(destinationPath)
        switch cliSymlinkStatus(at: path, expectedTarget: bundledBinaryPath) {
        case .linked:
            return .linked
        case .occupied, .foreign:
            throw ExternalAgentSetupError.pathOccupied(path)
        case .linkedElsewhere:
            let staged = path + ".\(UUID().uuidString)"
            guard symlink(expand(bundledBinaryPath), staged) == 0, rename(staged, path) == 0 else {
                let reason = String(cString: strerror(errno))
                unlink(staged)
                throw ExternalAgentSetupError.writeFailed(path: path, reason: reason)
            }
        case .missing:
            do {
                try FileManager.default.createDirectory(
                    at: URL(fileURLWithPath: path).deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: expand(bundledBinaryPath))
            } catch {
                throw ExternalAgentSetupError.writeFailed(path: path, reason: error.localizedDescription)
            }
        }
        return cliSymlinkStatus(at: path, expectedTarget: bundledBinaryPath)
    }

    /// Removes the link when it points at `bundledBinaryPath` or another copy of Ohm; returns false and leaves
    /// anything else alone.
    @discardableResult
    public func removeCLISymlink(
        from bundledBinaryPath: String,
        at destinationPath: String = ExternalAgentSetup.defaultCLILinkPath
    ) throws -> Bool {
        let path = expand(destinationPath)
        switch cliSymlinkStatus(at: path, expectedTarget: bundledBinaryPath) {
        case .missing, .occupied, .foreign:
            return false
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
        let tool = URL(fileURLWithPath: path)
        let contents = tool.deletingLastPathComponent().deletingLastPathComponent()
        let app = contents.deletingLastPathComponent()
        guard tool.lastPathComponent == "ohm", contents.lastPathComponent == "Contents", app.pathExtension == "app"
        else {
            return false
        }
        if let info = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist")) {
            return info["CFBundleIdentifier"] as? String == OhmUnixMCPServer.appBundleIdentifier
        }
        let name = app.deletingPathExtension().lastPathComponent
        return name.hasPrefix("Ohm") && !name.dropFirst(3).contains(where: \.isLetter)
    }

    // MARK: - Managed Skill

    private struct ManagedSkillTarget {
        let id: String
        let displayName: String
        let client: ExternalAgentClient?
        let pathComponents: [String]
    }

    /// Universal `~/.agents/skills/ohm/SKILL.md` plus per-agent skill paths for Claude Code, Codex, and Antigravity.
    private static let skillTargets: [ManagedSkillTarget] = [
        ManagedSkillTarget(
            id: "agents", displayName: "Shared Agents", client: nil,
            pathComponents: [".agents", "skills", "ohm", "SKILL.md"]),
        ManagedSkillTarget(
            id: "claude", displayName: "Claude Code", client: .claude,
            pathComponents: [".claude", "skills", "ohm", "SKILL.md"]),
        ManagedSkillTarget(
            id: "codex", displayName: "Codex", client: .codex, pathComponents: [".codex", "skills", "ohm", "SKILL.md"]),
        ManagedSkillTarget(
            id: "antigravity", displayName: "Antigravity", client: .antigravity,
            pathComponents: [".gemini", "antigravity", "skills", "ohm", "SKILL.md"]),
    ]

    /// What Ohm last wrote for each target, so it can tell its own copy from an edited, deleted or foreign one.
    private struct SkillManifest: Codable, Equatable {
        struct Entry: Codable, Equatable {
            var path: String
            var sha256: String
        }

        var version = 1
        var skills: [String: Entry] = [:]
    }

    /// Where each target's copy of the Ohm skill stands. Writes nothing.
    public static func skillsStatus(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        detectedAgents: Set<ExternalAgentClient>? = nil,
        manifestURL: URL? = nil
    ) -> [ManagedSkillTargetStatus] {
        let setup = ExternalAgentSetup(homeDirectory: homeDirectory, searchPaths: [])
        let manifest = (try? setup.readSkillManifest(at: manifestURL)) ?? SkillManifest()
        let detected = detectedAgents ?? detectSkillAgents(homeDirectory: homeDirectory)
        return skillTargets.map { target in
            let isDetected = target.client.map { detected.contains($0) } ?? true
            return setup.skillStatus(for: target, isDetected: isDetected, manifest: manifest)
        }
    }

    /// Writes the Ohm skill to `~/.agents/skills/ohm/SKILL.md` and each detected agent's skills folder.
    /// Everything else is left untouched: edited and deleted copies, user-owned `ohm` folders, and symlinks.
    @discardableResult
    public static func installSkillsAuto(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        detectedAgents: Set<ExternalAgentClient>? = nil,
        manifestURL: URL? = nil
    ) throws -> [ManagedSkillTargetStatus] {
        let setup = ExternalAgentSetup(homeDirectory: homeDirectory, searchPaths: [])
        let saved = try setup.readSkillManifest(at: manifestURL)
        var manifest = saved
        let detected = detectedAgents ?? detectSkillAgents(homeDirectory: homeDirectory)
        let skill = Data(SkillsCatalog.agentSkillFile.utf8)
        var failure: Error?
        for target in skillTargets {
            let isDetected = target.client.map { detected.contains($0) } ?? true
            let status = setup.skillStatus(for: target, isDetected: isDetected, manifest: manifest)
            guard [.notInstalled, .stale, .installed].contains(status.state) else { continue }
            do {
                if status.state != .installed {
                    try setup.writeAtomically(skill, to: URL(fileURLWithPath: status.destinationPath), scope: .project)
                }
                manifest.skills[target.id] = .init(path: status.destinationPath, sha256: sha256(skill))
            } catch {
                failure = failure ?? error
            }
        }
        if manifest != saved {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try setup.writeAtomically(encoder.encode(manifest), to: setup.skillManifestURL(manifestURL), scope: .user)
        }
        if let failure { throw failure }
        return skillTargets.map { target in
            let isDetected = target.client.map { detected.contains($0) } ?? true
            return setup.skillStatus(for: target, isDetected: isDetected, manifest: manifest)
        }
    }

    private static func detectSkillAgents(homeDirectory: URL) -> Set<ExternalAgentClient> {
        let found = Set(
            HarnessDiscovery.scan(homeDirectory: homeDirectory, checkAuth: false).harnesses.map(\.providerID))
        let clients: [ExternalAgentClient] = [.claude, .codex, .antigravity]
        return Set(
            clients.filter { client in
                found.contains(client.rawValue)
                    || ExternalAgentSetup(homeDirectory: homeDirectory, searchPaths: []).markerExists(for: client)
            })
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func skillManifestURL(_ override: URL?) -> URL {
        override ?? home("Library/Application Support/Ohm/cli-skills-manifest.json")
    }

    private func readSkillManifest(at override: URL?) throws -> SkillManifest {
        let url = skillManifestURL(override)
        guard FileManager.default.fileExists(atPath: url.path) else { return SkillManifest() }
        do {
            return try JSONDecoder().decode(SkillManifest.self, from: Data(contentsOf: url))
        } catch {
            throw ExternalAgentSetupError.unreadableConfig(path: url.path, reason: error.localizedDescription)
        }
    }

    private func skillStatus(
        for target: ManagedSkillTarget, isDetected: Bool, manifest: SkillManifest
    ) -> ManagedSkillTargetStatus {
        let destination = target.pathComponents.reduce(homeDirectory) { $0.appendingPathComponent($1) }
        let written = manifest.skills[target.id].flatMap { $0.path == destination.path ? $0.sha256 : nil }
        let state =
            isDetected ? skillState(components: target.pathComponents, writtenSHA256: written) : .agentNotDetected
        return ManagedSkillTargetStatus(
            id: target.id, agentName: target.displayName, destinationPath: destination.path, state: state)
    }

    private func skillState(components: [String], writtenSHA256: String?) -> ManagedSkillTargetStatus.State {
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
        if found == Self.sha256(Data(SkillsCatalog.agentSkillFile.utf8)) { return .installed }
        guard let writtenSHA256 else { return .foreign }
        return found == writtenSHA256 ? .stale : .edited
    }

    // MARK: - Helpers

    private func home(_ relative: String) -> URL {
        homeDirectory.appendingPathComponent(relative)
    }

    private func expand(_ path: String) -> String {
        path.hasPrefix("~/") ? homeDirectory.appendingPathComponent(String(path.dropFirst(2))).path : path
    }

    private func findExecutable(_ name: String) -> String? {
        searchPaths.lazy
            .map { URL(fileURLWithPath: $0).appendingPathComponent(name).path }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private func markerExists(for client: ExternalAgentClient) -> Bool {
        let markers: [String] =
            switch client {
            case .claude: [home(".claude").path]
            case .codex: [home(".codex").path]
            case .cursor: [home(".cursor").path, "/Applications/Cursor.app"]
            case .opencode: [home(".config/opencode").path]
            case .antigravity: [home(".gemini/antigravity").path, "/Applications/Antigravity.app"]
            }
        return markers.contains { FileManager.default.fileExists(atPath: $0) }
    }

    /// The registered `ohm` command + arguments, nil when absent; throws when the file exists but can't be parsed.
    func registeredCommand(for client: ExternalAgentClient, at url: URL) throws -> [String]? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        if client == .codex {
            let text = try readText(url)
            guard let block = Self.codexBlockRange(in: Self.lines(text)) else { return nil }
            let body = Self.lines(text)[block]
            let command = body.lazy.compactMap { Self.tomlValue(of: "command", in: $0).flatMap(Self.tomlString) }.first
            let args =
                body.lazy.compactMap { Self.tomlValue(of: "args", in: $0).flatMap(Self.tomlStringArray) }.first ?? []
            return command.map { [$0] + args } ?? []
        }
        let root = try readJSONObject(url)
        if client == .opencode {
            guard let entry = (root["mcp"] as? [String: Any])?[Self.serverName] as? [String: Any] else { return nil }
            return (entry["command"] as? [String]) ?? []
        }
        guard let entry = (root["mcpServers"] as? [String: Any])?[Self.serverName] as? [String: Any] else { return nil }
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
        let key = client == .opencode ? "mcp" : "mcpServers"
        var servers = (root[key] as? [String: Any]) ?? [:]
        servers[serverName] = value
        root[key] = servers
    }

    private func readText(_ url: URL) throws -> String {
        do {
            return try String(contentsOf: url, encoding: .utf8)
        } catch {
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
        guard
            let data = try? JSONSerialization.data(
                withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else {
            throw ExternalAgentSetupError.writeFailed(path: url.path, reason: "couldn't encode JSON")
        }
        try writeAtomically(data + Data("\n".utf8), to: url, scope: scope)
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
        } catch {
            throw ExternalAgentSetupError.writeFailed(path: url.path, reason: error.localizedDescription)
        }
    }

    // MARK: Codex TOML

    private static func codexBlock(binaryPath: String) -> String {
        let args = serverArguments.map(tomlQuote).joined(separator: ", ")
        return "[mcp_servers.\(serverName)]\ncommand = \(tomlQuote(binaryPath))\nargs = [\(args)]\n"
    }

    /// Replaces (or with nil removes) the `[mcp_servers.ohm]` table and its subtables, leaving the rest byte-for-byte.
    private func writeCodexEntry(at url: URL, binaryPath: String?) throws {
        let text = FileManager.default.fileExists(atPath: url.path) ? try readText(url) : ""
        var lines = Self.lines(text)
        if lines.last == "" { lines.removeLast() }
        let block = Self.codexBlockRange(in: lines)
        if block == nil, Self.hasInlineCodexEntry(lines) {
            throw ExternalAgentSetupError.unreadableConfig(
                path: url.path, reason: "Ohm is defined inline under [mcp_servers]; edit that entry by hand")
        }
        var replacement =
            binaryPath.map { Self.lines(Self.codexBlock(binaryPath: $0)).dropLast() }.map(Array.init) ?? []
        if let block {
            if !replacement.isEmpty, block.upperBound < lines.count,
                !lines[block.upperBound].trimmingCharacters(in: .whitespaces).isEmpty
            {
                replacement.append("")
            }
            lines.replaceSubrange(block, with: replacement)
        } else if !replacement.isEmpty {
            if let last = lines.last, !last.trimmingCharacters(in: .whitespaces).isEmpty { lines.append("") }
            lines += replacement
        }
        while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
        try writeAtomically(Data((lines.joined(separator: "\n") + "\n").utf8), to: url, scope: .user)
    }

    private static func lines(_ text: String) -> [String] {
        text.components(separatedBy: "\n")
    }

    private static func tableName(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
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
            if lines[end].trimmingCharacters(in: .whitespaces).hasPrefix("[[") { break }
            if let table = tableName(lines[end]), !table.hasPrefix(name + ".") { break }
            end += 1
        }
        // Blank lines and comments just above the next table belong to it.
        while end > start + 1,
            lines[end - 1].trimmingCharacters(in: .whitespaces).isEmpty
                || lines[end - 1].trimmingCharacters(in: .whitespaces).hasPrefix("#")
        {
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
            let key = line.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\"", with: "")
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
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix(key), let eq = trimmed.firstIndex(of: "="),
            trimmed[..<eq].trimmingCharacters(in: .whitespaces) == key
        else { return nil }
        return trimmed[trimmed.index(after: eq)...].trimmingCharacters(in: .whitespaces)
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
        var text = Substring(raw.trimmingCharacters(in: .whitespaces))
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
