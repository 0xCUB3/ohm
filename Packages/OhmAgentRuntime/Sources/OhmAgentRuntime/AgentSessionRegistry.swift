import Darwin
import Foundation
import OhmCore

public enum ArtifactJailError: Error, Sendable, Equatable {
    case invalidPath(String)
    case pathEscapesJail(String)
}

/// Strictly confines file operations inside a single canonical `./artifacts/` directory,
/// rejecting `..` traversal, `~` expansion, outside absolute paths, and symlinks.
public struct ArtifactJail: Sendable {
    public let rootDirectory: URL

    public init(rootDirectory: URL? = nil) {
        let base =
            rootDirectory
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            .appendingPathComponent("artifacts", isDirectory: true)
        self.rootDirectory = base.standardizedFileURL
    }

    public var canonicalRootPath: String {
        Self.canonicalizeWithAncestors(rootDirectory).path
    }

    public func resolveURL(for rawPath: String, createRootIfNeeded: Bool) throws -> URL {
        guard !rawPath.isEmpty,
            !rawPath.contains("\0"),
            !rawPath.hasPrefix("~")
        else {
            throw ArtifactJailError.invalidPath(rawPath)
        }
        let segments = rawPath.split(separator: "/", omittingEmptySubsequences: false)
        if segments.contains("..") {
            throw ArtifactJailError.pathEscapesJail(rawPath)
        }

        if createRootIfNeeded {
            try FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        }

        let canonicalRoot = Self.canonicalizeWithAncestors(rootDirectory)
        let candidate: URL
        if rawPath.hasPrefix("/") {
            candidate = URL(fileURLWithPath: rawPath).standardizedFileURL
        } else {
            var rel = rawPath
            while rel.hasPrefix("./") {
                rel.removeFirst(2)
            }
            if rel.isEmpty || rel == "." || rel == "artifacts" {
                candidate = canonicalRoot
            } else if rel.hasPrefix("artifacts/") {
                let tail = String(rel.dropFirst("artifacts/".count))
                candidate =
                    tail.isEmpty ? canonicalRoot : canonicalRoot.appendingPathComponent(tail).standardizedFileURL
            } else {
                candidate = canonicalRoot.appendingPathComponent(rel).standardizedFileURL
            }
        }

        // Canonicalize any existing prefix of candidate and verify containment.
        let resolvedCandidate = Self.canonicalizeWithAncestors(candidate)
        let rootPath = canonicalRoot.path
        guard resolvedCandidate.path == rootPath || resolvedCandidate.path.hasPrefix(rootPath + "/") else {
            throw ArtifactJailError.pathEscapesJail(rawPath)
        }

        // Reject any symlink inside the jail itself (even if pointing inside or dangling).
        if resolvedCandidate.path != rootPath {
            let suffix = String(resolvedCandidate.path.dropFirst(rootPath.count + 1))
            var cursor = canonicalRoot
            for part in suffix.split(separator: "/") {
                cursor = cursor.appendingPathComponent(String(part), isDirectory: false)
                var st = stat()
                if Darwin.lstat(cursor.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK {
                    throw ArtifactJailError.pathEscapesJail(rawPath)
                }
            }
        }

        return resolvedCandidate
    }

    public func relativePath(for resolvedURL: URL) -> String {
        let rootPath = canonicalRootPath
        let full = resolvedURL.path
        if full == rootPath {
            return "artifacts"
        }
        if full.hasPrefix(rootPath + "/") {
            return "artifacts/" + String(full.dropFirst(rootPath.count + 1))
        }
        return resolvedURL.lastPathComponent
    }

    private static func canonicalizeWithAncestors(_ url: URL) -> URL {
        let standardized = url.standardizedFileURL
        var tail: [String] = []
        var probe = standardized
        let fm = FileManager.default
        while !fm.fileExists(atPath: probe.path) {
            let parent = probe.deletingLastPathComponent()
            if parent.path == probe.path { break }
            tail.append(probe.lastPathComponent)
            probe = parent
        }
        var resolved = probe.resolvingSymlinksInPath().standardizedFileURL
        for part in tail.reversed() {
            resolved = resolved.appendingPathComponent(part, isDirectory: false)
        }
        return resolved.standardizedFileURL
    }
}

public enum AgentSessionStatus: String, Sendable, Codable, Hashable, CaseIterable {
    case running
    case paused
    case completed
    case stopped
    case archived
}

public struct AgentSessionRecord: Sendable, Codable, Identifiable, Hashable {
    public let id: UUID
    public var title: String
    public var harnessName: String
    public var status: AgentSessionStatus
    public let createdAt: Date
    public var updatedAt: Date
    public var steeringInstructions: [String]
    public var queuedPrompts: [String]
    public var backgroundTabIDs: [UUID]
    public var lastSummary: String?

    public init(
        id: UUID = UUID(),
        title: String,
        harnessName: String,
        status: AgentSessionStatus = .running,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        steeringInstructions: [String] = [],
        queuedPrompts: [String] = [],
        backgroundTabIDs: [UUID] = [],
        lastSummary: String? = nil
    ) {
        self.id = id
        self.title = title
        self.harnessName = harnessName
        self.status = status
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.steeringInstructions = steeringInstructions
        self.queuedPrompts = queuedPrompts
        self.backgroundTabIDs = backgroundTabIDs
        self.lastSummary = lastSummary
    }
}

public enum AgentSessionRegistryError: Error, Sendable, Equatable, CustomStringConvertible {
    case sessionNotFound(UUID)
    case invalidInput(String)

    public var description: String {
        switch self {
        case .sessionNotFound(let id): "Session not found: \(id.uuidString)"
        case .invalidInput(let message): message
        }
    }
}

/// Manages live and persisted agent sessions with lazy zero-I/O initialization
/// and strict Private Space zero-disk-I/O isolation.
public actor AgentSessionRegistry {
    public nonisolated let directoryURL: URL
    public nonisolated let isPrivateSpace: Bool

    private var records: [UUID: AgentSessionRecord] = [:]
    private var loadedFromDisk = false

    public static var defaultDirectoryURL: URL {
        let base =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(
                "Library/Application Support", isDirectory: true)
        return
            base
            .appendingPathComponent("Ohm", isDirectory: true)
            .appendingPathComponent("run", isDirectory: true)
            .appendingPathComponent("sessions", isDirectory: true)
    }

    public init(
        directoryURL: URL = AgentSessionRegistry.defaultDirectoryURL,
        isPrivateSpace: Bool = false
    ) {
        self.directoryURL = directoryURL.standardizedFileURL
        self.isPrivateSpace = isPrivateSpace
    }

    private var storeFileURL: URL {
        directoryURL.appendingPathComponent("sessions.json", isDirectory: false)
    }

    @discardableResult
    public func createSession(
        id: UUID = UUID(),
        title: String,
        harnessName: String,
        status: AgentSessionStatus = .running,
        backgroundTabIDs: [UUID] = [],
        lastSummary: String? = nil
    ) throws -> AgentSessionRecord {
        loadIfNeeded()
        let now = Date()
        let record = AgentSessionRecord(
            id: id,
            title: title,
            harnessName: harnessName,
            status: status,
            createdAt: now,
            updatedAt: now,
            steeringInstructions: [],
            queuedPrompts: [],
            backgroundTabIDs: backgroundTabIDs,
            lastSummary: lastSummary
        )
        records[record.id] = record
        try persistIfAllowed()
        return record
    }

    public func listSessions(includeArchived: Bool = false) -> [AgentSessionRecord] {
        loadIfNeeded()
        return records.values
            .filter { includeArchived || $0.status != .archived }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    public func session(id: UUID) -> AgentSessionRecord? {
        loadIfNeeded()
        return records[id]
    }

    public func resolveSessionID(_ raw: String) -> UUID? {
        if let exact = UUID(uuidString: raw) {
            return exact
        }
        loadIfNeeded()
        let lowered = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lowered.isEmpty else { return nil }
        let matches = records.keys.filter { $0.uuidString.lowercased().hasPrefix(lowered) }
        return matches.count == 1 ? matches.first : nil
    }

    @discardableResult
    public func resume(id: UUID, prompt: String? = nil) throws -> AgentSessionRecord {
        loadIfNeeded()
        guard var record = records[id] else {
            throw AgentSessionRegistryError.sessionNotFound(id)
        }
        record.status = .running
        if let prompt {
            let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                record.queuedPrompts.append(trimmed)
            }
        }
        record.updatedAt = Date()
        records[id] = record
        try persistIfAllowed()
        return record
    }

    @discardableResult
    public func steer(id: UUID, instruction: String) throws -> AgentSessionRecord {
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AgentSessionRegistryError.invalidInput("Steering instruction cannot be empty")
        }
        loadIfNeeded()
        guard var record = records[id] else {
            throw AgentSessionRegistryError.sessionNotFound(id)
        }
        record.steeringInstructions.append(trimmed)
        record.updatedAt = Date()
        records[id] = record
        try persistIfAllowed()
        return record
    }

    @discardableResult
    public func queue(id: UUID, prompt: String) throws -> AgentSessionRecord {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AgentSessionRegistryError.invalidInput("Queued prompt cannot be empty")
        }
        loadIfNeeded()
        guard var record = records[id] else {
            throw AgentSessionRegistryError.sessionNotFound(id)
        }
        record.queuedPrompts.append(trimmed)
        record.updatedAt = Date()
        records[id] = record
        try persistIfAllowed()
        return record
    }

    @discardableResult
    public func stop(id: UUID, summary: String? = nil) throws -> AgentSessionRecord {
        loadIfNeeded()
        guard var record = records[id] else {
            throw AgentSessionRegistryError.sessionNotFound(id)
        }
        record.status = .stopped
        if let summary {
            record.lastSummary = summary
        }
        record.updatedAt = Date()
        records[id] = record
        try persistIfAllowed()
        return record
    }

    @discardableResult
    public func complete(id: UUID, summary: String? = nil) throws -> AgentSessionRecord {
        loadIfNeeded()
        guard var record = records[id] else {
            throw AgentSessionRegistryError.sessionNotFound(id)
        }
        record.status = .completed
        if let summary {
            record.lastSummary = summary
        }
        record.updatedAt = Date()
        records[id] = record
        try persistIfAllowed()
        return record
    }

    @discardableResult
    public func archive(id: UUID) throws -> AgentSessionRecord {
        loadIfNeeded()
        guard var record = records[id] else {
            throw AgentSessionRegistryError.sessionNotFound(id)
        }
        record.status = .archived
        record.updatedAt = Date()
        records[id] = record
        try persistIfAllowed()
        return record
    }

    @discardableResult
    public func delete(id: UUID) throws -> Bool {
        loadIfNeeded()
        guard records.removeValue(forKey: id) != nil else {
            return false
        }
        try persistIfAllowed()
        return true
    }

    // MARK: - Persistence

    private func loadIfNeeded() {
        guard !loadedFromDisk else { return }
        loadedFromDisk = true
        guard !isPrivateSpace else { return }
        let fileURL = storeFileURL
        guard FileManager.default.fileExists(atPath: fileURL.path),
            let data = try? Data(contentsOf: fileURL)
        else {
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let list = try? decoder.decode([AgentSessionRecord].self, from: data) {
            for item in list {
                records[item.id] = item
            }
        }
    }

    private func persistIfAllowed() throws {
        guard !isPrivateSpace else { return }
        let fm = FileManager.default
        if !fm.fileExists(atPath: directoryURL.path) {
            try fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            _ = chmod(directoryURL.path, 0o700)
        }
        let sorted = records.values.sorted { $0.createdAt < $1.createdAt }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(sorted)
        try data.write(to: storeFileURL, options: .atomic)
        _ = chmod(storeFileURL.path, 0o600)
    }
}

public enum OhmCLITopRoute: Sendable, Equatable {
    case usage
    /// `--help`/`-h` anywhere, or `ohm help [command]`; carries the command to describe when it is a known one.
    case help(String?)
    /// A leading flag that is neither a known command nor an `ohm exec` option (`ohm --version`).
    case unknownOption(String)
    /// `--socket` or `--nonce` left without its value by `extractLiveTarget`.
    case missingValue(String)
    case subcommand(String, [String])
    case openURL(URL)
    case execPrompt([String])
}

/// Where to reach the running Ohm app: `--socket <path>` and `--nonce <key>` (as copied by Connect Terminal Tools).
public struct OhmLiveTarget: Sendable, Equatable {
    public var socketPath: String?
    public var nonce: String?
    /// The chat an `ohm mcp` works for, when `ohmd` runs it for one.
    public var chatID: UUID?

    /// The Space new tabs open in, or nil for the one on screen.
    public var spaceID: UUID?

    public init(socketPath: String? = nil, nonce: String? = nil, chatID: UUID? = nil, spaceID: UUID? = nil) {
        self.socketPath = socketPath
        self.nonce = nonce
        self.chatID = chatID
        self.spaceID = spaceID
    }

    public var isSpecified: Bool { socketPath != nil || nonce != nil }
}

public struct OhmCLIExecOptions: Sendable, Equatable {
    public var model: String?
    /// Harness named by `--harness`; nil means `auto`.
    public var harness: HarnessKind?
    public var modelTier: ModelTier = .auto
    public var effortLabel: String = "medium"
    public var effort: HarnessReasoningEffort = .medium
    public var fastMode: Bool = false
    public var timeoutSeconds: TimeInterval?
    public var trustDialMode: TrustDialMode = .ask
    public var permissionMode: HarnessPermissionMode = .guardMode
    public var workingDirectoryPath: String?
    public var space: String?
    public var asJSON: Bool = false
    public var isPrivate: Bool = false
    public var prompt: String = ""

    public init() {}
}

public enum OhmCLISkillsCommand: Sendable, Equatable {
    case installAuto
    case status(asJSON: Bool)
}

/// `ohm browse script`: JavaScript for the running Ohm app's `browser_repl`.
public struct OhmCLIBrowseScript: Sendable, Equatable {
    public enum Source: Sendable, Equatable {
        case code(String)
        case file(String)
        case stdin
    }

    public var source: Source
    /// Close every tab the script opens once it ends, however it ends.
    public var closesTabs: Bool

    public init(source: Source, closesTabs: Bool = false) {
        self.source = source
        self.closesTabs = closesTabs
    }

    /// What `browser_repl` runs. The prefix shares the first line, so error line numbers match the script's.
    public func wrapped(_ code: String) -> String {
        closesTabs ? "closeTabsOnExit(); " + code : code
    }

    /// Splits a `browser_repl` reply into the script's console output and its result, the last line.
    public static func splitReply(_ reply: String) -> (logs: String?, valueJSON: String) {
        guard let end = reply.lastIndex(of: "\n") else { return (nil, reply) }
        return (String(reply[..<end]), String(reply[reply.index(after: end)...]))
    }
}

/// `ohm computer <action>`: one `computer` tool call, with its arguments already checked.
public struct OhmCLIComputerCommand: Sendable, Equatable {
    public let action: BrowserComputerAction
    public let arguments: [String: JSONValue]

    public init(action: BrowserComputerAction, arguments: [String: JSONValue] = [:]) {
        self.action = action
        self.arguments = arguments
    }

    public var toolArguments: [String: Any] {
        var out = (OhmJSON.object(arguments) as? [String: Any]) ?? [:]
        out["action"] = action.rawValue
        // A command line reads nodes, and its person asked for the picture by name.
        if action == .tree { out["nodes"] = true }
        if action == .screenshot { out["picture"] = true }
        return out
    }
}

public enum OhmCLIVaultCommand: Equatable, Sendable {
    case list(origin: String?, asJSON: Bool)
    case fill(tabID: UUID?, credentialID: UUID, asJSON: Bool)
    case totp(tabID: UUID?, credentialID: UUID, asJSON: Bool)
    case passkey(tabID: UUID?, credentialID: UUID, asJSON: Bool)

    public var toolName: String {
        switch self {
        case .list: "vault_list"
        case .fill: "vault_fill"
        case .totp: "vault_totp"
        case .passkey: "vault_passkey"
        }
    }

    public var toolArguments: [String: Any] {
        switch self {
        case .list(let origin, _):
            return origin.map { ["origin": $0] } ?? [:]
        case .fill(let tabID, let credentialID, _),
            .totp(let tabID, let credentialID, _),
            .passkey(let tabID, let credentialID, _):
            var args: [String: Any] = ["credentialID": credentialID.uuidString]
            if let tabID { args["tabID"] = tabID.uuidString }
            return args
        }
    }

    public var asJSON: Bool {
        switch self {
        case .list(_, let j), .fill(_, _, let j), .totp(_, _, let j), .passkey(_, _, let j): j
        }
    }
}

public enum OhmCLIArgParser {
    public static let knownSubcommands: Set<String> = [
        "guide", "skills", "memory", "doctor", "session", "repl", "mcp", "connect", "exec",
        "status", "tabs", "open", "browse", "snapshot", "act", "screenshot", "devices", "sync",
        "service", "computer", "vault", "space",
    ]
    private static let execValueFlags: Set<String> = [
        "--model", "--harness", "--effort", "--speed", "--timeout", "--permission", "--cwd", "--space",
    ]
    private static let execSwitchFlags: Set<String> = ["--json", "--incognito"]
    private static let liveTargetFlags: Set<String> = ["--socket", "--nonce", "--chat", "--home-space"]
    private static let computerStringFlags: [String: String] = [
        "--app": "app", "--bundle-id": "bundleId", "--ref": "ref", "--text": "text", "--key": "key",
        "--to-ref": "toRef", "--button": "button", "--direction": "direction", "--path": "path",
    ]
    private static let computerNumberFlags: [String: String] = [
        "--pid": "pid", "--window-id": "windowId", "--x": "x", "--y": "y", "--depth": "depth",
        "--max-nodes": "maxNodes", "--to-x": "toX", "--to-y": "toY", "--count": "count", "--pages": "pages",
        "--seconds": "seconds",
    ]
    private static let computerSwitchFlags: [String: String] = [
        "--front": "front", "--replace": "replace", "--gone": "gone", "--picture": "picture", "--full": "full",
    ]

    /// Removes every `--socket <path>` / `--nonce <key>` pair so a pasted Connect Terminal Tools command works
    /// in front of any subcommand and the session key can never leak into an agent prompt. A flag missing its
    /// value (`--socket --nonce <key>`) stays in `rest` so the caller reports it instead of eating the next flag.
    public static func extractLiveTarget(_ args: [String]) -> (target: OhmLiveTarget, rest: [String]) {
        var target = OhmLiveTarget()
        var rest: [String] = []
        var i = 0
        while i < args.count {
            if liveTargetFlags.contains(args[i]), i + 1 < args.count, !args[i + 1].hasPrefix("--") {
                switch args[i] {
                case "--socket": target.socketPath = args[i + 1]
                case "--chat": target.chatID = UUID(uuidString: args[i + 1])
                case "--home-space": target.spaceID = UUID(uuidString: args[i + 1])
                default: target.nonce = args[i + 1]
                }
                i += 2
            } else {
                rest.append(args[i])
                i += 1
            }
        }
        return (target, rest)
    }

    /// Routes the arguments left after `extractLiveTarget`. A bare `ohm --socket … --nonce …` checks the connection
    /// when typed in a terminal and serves MCP over stdio when an MCP client launches it.
    public static func routeTopLevel(
        _ args: [String],
        liveTargetGiven: Bool = false,
        stdinIsTTY: Bool = true
    ) -> OhmCLITopRoute {
        guard let first = args.first else {
            return liveTargetGiven ? .subcommand(stdinIsTTY ? "status" : "mcp", []) : .usage
        }
        if let dangling = args.first(where: liveTargetFlags.contains) {
            return .missingValue(dangling)
        }
        if first == "help" || args.contains("--help") || args.contains("-h") {
            let named = (first == "help" ? args.dropFirst().first : first).flatMap {
                knownSubcommands.contains($0) ? $0 : nil
            }
            return .help(named)
        }
        if knownSubcommands.contains(first) {
            return .subcommand(first, Array(args.dropFirst()))
        }
        if first.hasPrefix("-"), !execValueFlags.contains(first), !execSwitchFlags.contains(first) {
            return .unknownOption(first)
        }
        if first.contains("://"), let url = normalizedOpenURL(first) {
            return .openURL(url)
        }
        return .execPrompt(args)
    }

    /// An http(s) URL for `ohm open`; a bare host such as `example.com/docs` gets `https://`, except loopback
    /// dev servers (`localhost:3000`, `127.0.0.1:8000`), which rarely speak TLS and get `http://`.
    public static func normalizedOpenURL(_ raw: String) -> URL? {
        var candidate = raw
        if !raw.contains("://") {
            let host = URL(string: "http://" + raw)?.host?.lowercased() ?? ""
            let isLoopback =
                host == "localhost" || host.hasSuffix(".localhost") || host.hasPrefix("127.") || host == "::1"
            candidate = (isLoopback ? "http://" : "https://") + raw
        }
        guard let url = URL(string: candidate),
            let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
            let host = url.host, !host.isEmpty
        else { return nil }
        return url
    }

    public static func parseSkills(_ args: [String]) throws -> OhmCLISkillsCommand {
        switch (args.first, Array(args.dropFirst())) {
        case ("install", []), ("install", ["--auto"]): return .installAuto
        case ("status", []): return .status(asJSON: false)
        case ("status", ["--json"]): return .status(asJSON: true)
        default:
            throw AgentSessionRegistryError.invalidInput(
                "Usage: ohm skills install [--auto] | status [--json]")
        }
    }

    /// The `browser_spaces` arguments of `ohm space`: none to list, else one setup. Files and folders may be relative to
    /// `directory`, where the command runs.
    public static func parseSpace(
        _ args: [String], in directory: String = FileManager.default.currentDirectoryPath
    ) throws -> [String: Any] {
        let args = args.filter { $0 != "--json" }
        guard let space = args.first else { return [:] }
        let usage = AgentSessionRegistryError.invalidInput("Run `ohm space --help` for usage.")
        guard !space.hasPrefix("--") else { throw usage }
        func path(_ raw: String) -> String {
            URL(
                filePath: (raw as NSString).expandingTildeInPath,
                relativeTo: URL(filePath: directory, directoryHint: .isDirectory)
            )
            .standardizedFileURL
            .path
        }
        var setup: [String: Any] = ["space": space]
        var pages: [[String: Any]] = []
        var chat: [String: Any]?
        var folder: String?
        var i = 1
        while i < args.count {
            let flag = args[i]
            if flag == "--separate" {
                setup["sharesSignIns"] = false
                i += 1
                continue
            }
            if flag == "--chat" {
                chat = chat ?? [:]
                i += 1
                continue
            }
            guard i + 1 < args.count else { throw usage }
            let value = args[i + 1]
            i += 2
            switch flag {
            case "--name", "--symbol", "--color", "--note", "--instructions", "--tracker":
                setup[String(flag.dropFirst(2))] = value
            case "--project-folder": setup["projectFolder"] = path(value)
            case "--folder": folder = value
            case "--pin", "--save", "--open":
                let isFile =
                    !value.contains("://")
                    && ("./~".contains(value.first ?? " ") || FileManager.default.fileExists(atPath: path(value)))
                var page: [String: Any] = ["url": isFile ? path(value) : value]
                page["as"] = ["--pin": "pinned", "--save": "saved", "--open": "open"][flag]
                if flag == "--save" { page["folder"] = folder }
                pages.append(page)
            case "--cwd": chat = (chat ?? [:]).merging(["folder": path(value)]) { $1 }
            case "--message": chat = (chat ?? [:]).merging(["message": value]) { $1 }
            default: throw usage
            }
        }
        if !pages.isEmpty { setup["pages"] = pages }
        if let chat { setup["chat"] = chat }
        return setup
    }

    public static func parseBrowse(_ args: [String]) throws -> OhmCLIBrowseScript {
        let usage = AgentSessionRegistryError.invalidInput(
            "Usage: ohm browse script [-e <code> | --file <path>] [--close] (reads the script from stdin otherwise)")
        guard args.first == "script" else { throw usage }
        var script = OhmCLIBrowseScript(source: .stdin)
        var i = 1
        while i < args.count {
            switch args[i] {
            case "-e" where i + 1 < args.count && script.source == .stdin:
                script.source = .code(args[i + 1])
                i += 2
            case "--file" where i + 1 < args.count && script.source == .stdin:
                script.source = .file(args[i + 1])
                i += 2
            case "--close":
                script.closesTabs = true
                i += 1
            default:
                throw usage
            }
        }
        return script
    }

    public static func parseComputer(_ args: [String]) throws -> OhmCLIComputerCommand {
        guard let action = args.first.flatMap(BrowserComputerAction.init(rawValue:)) else {
            let known = BrowserComputerAction.allCases.map(\.rawValue).joined(separator: "|")
            throw AgentSessionRegistryError.invalidInput("Usage: ohm computer <\(known)> [flags]")
        }
        var arguments: [String: JSONValue] = [:]
        var i = 1
        while i < args.count {
            let flag = args[i]
            guard i + 1 < args.count else { throw AgentSessionRegistryError.invalidInput("Missing value for \(flag)") }
            // Values may start with `-`: a display left of the main one has negative coordinates.
            let value = args[i + 1]
            if let name = computerStringFlags[flag] {
                arguments[name] = .string(value)
            } else if let name = computerNumberFlags[flag] {
                guard let number = Double(value) else {
                    throw AgentSessionRegistryError.invalidInput("Invalid \(flag) '\(value)' (expected a number)")
                }
                arguments[name] = .number(number)
            } else if flag == "--modifiers" {
                arguments["modifiers"] = .array(
                    value.split(whereSeparator: { $0 == "," || $0 == "+" }).map { .string(String($0)) })
            } else if let name = computerSwitchFlags[flag] {
                arguments[name] = .bool(value == "true")
            } else if flag == "--steps" {
                guard let steps = try? JSONDecoder().decode(JSONValue.self, from: Data(value.utf8)) else {
                    throw AgentSessionRegistryError.invalidInput("Invalid --steps (expected a JSON array)")
                }
                arguments["steps"] = steps
            } else {
                throw AgentSessionRegistryError.invalidInput("Unknown option '\(flag)'")
            }
            i += 2
        }
        return OhmCLIComputerCommand(action: action, arguments: try action.validatedArguments(arguments))
    }

    public static func parseExec(_ args: [String]) throws -> OhmCLIExecOptions {
        var opts = OhmCLIExecOptions()
        var promptParts: [String] = []
        var i = 0
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--model":
                guard i + 1 < args.count else {
                    throw AgentSessionRegistryError.invalidInput("Missing value for --model")
                }
                opts.model = args[i + 1]
                i += 2
            case "--harness":
                guard i + 1 < args.count else {
                    throw AgentSessionRegistryError.invalidInput("Missing value for --harness")
                }
                opts.harness = try harnessKind(forFlag: args[i + 1])
                i += 2
            case "--effort":
                guard i + 1 < args.count else {
                    throw AgentSessionRegistryError.invalidInput("Missing value for --effort")
                }
                let raw = args[i + 1].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                opts.effortLabel = raw
                switch raw {
                case "off", "none":
                    opts.effort = .off
                    opts.modelTier = .fast
                case "minimal":
                    opts.effort = .minimal
                    opts.modelTier = .fast
                case "low":
                    opts.effort = .low
                    opts.modelTier = .fast
                case "medium":
                    opts.effort = .medium
                    opts.modelTier = .auto
                case "high":
                    opts.effort = .high
                    opts.modelTier = .smart
                case "xhigh":
                    opts.effort = .xhigh
                    opts.modelTier = .best
                case "max", "ultrabrowse":
                    opts.effort = .max
                    opts.modelTier = .best
                default:
                    throw AgentSessionRegistryError.invalidInput(
                        "Invalid --effort '\(args[i + 1])' (expected off|minimal|low|medium|high|xhigh|max|ultrabrowse)"
                    )
                }
                i += 2
            case "--speed":
                guard i + 1 < args.count else {
                    throw AgentSessionRegistryError.invalidInput("Missing value for --speed")
                }
                let raw = args[i + 1].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                switch raw {
                case "default", "standard": opts.fastMode = false
                case "fast": opts.fastMode = true
                default:
                    throw AgentSessionRegistryError.invalidInput(
                        "Invalid --speed '\(args[i + 1])' (expected default|fast)")
                }
                i += 2
            case "--timeout":
                guard i + 1 < args.count else {
                    throw AgentSessionRegistryError.invalidInput("Missing value for --timeout")
                }
                guard let seconds = parseDurationSeconds(args[i + 1]) else {
                    throw AgentSessionRegistryError.invalidInput("Invalid --timeout '\(args[i + 1])'")
                }
                opts.timeoutSeconds = seconds
                i += 2
            case "--permission":
                guard i + 1 < args.count else {
                    throw AgentSessionRegistryError.invalidInput("Missing value for --permission")
                }
                let raw = args[i + 1].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                switch raw {
                case "ask":
                    opts.trustDialMode = .ask
                    opts.permissionMode = .guardMode
                case "guard", "look":
                    opts.trustDialMode = .look
                    opts.permissionMode = .guardMode
                case "full-access":
                    opts.trustDialMode = .handsFree
                    opts.permissionMode = .fullAccess
                case "hands-free", "handsfree":
                    opts.trustDialMode = .handsFree
                    opts.permissionMode = .guardMode
                default:
                    throw AgentSessionRegistryError.invalidInput(
                        "Invalid --permission '\(args[i + 1])' (expected ask|guard|full-access)")
                }
                i += 2
            case "--cwd":
                guard i + 1 < args.count else {
                    throw AgentSessionRegistryError.invalidInput("Missing value for --cwd")
                }
                opts.workingDirectoryPath = args[i + 1]
                i += 2
            case "--space":
                guard i + 1 < args.count else {
                    throw AgentSessionRegistryError.invalidInput("Missing value for --space")
                }
                opts.space = args[i + 1]
                i += 2
            case "--json":
                opts.asJSON = true
                i += 1
            case "--incognito":
                opts.isPrivate = true
                i += 1
            default:
                promptParts.append(arg)
                i += 1
            }
        }
        if opts.isPrivate {
            opts.permissionMode = .guardMode
        } else if opts.workingDirectoryPath?.isEmpty == false {
            // Whoever names a folder wants the agent to work in it. What it does on the web is asked as ever.
            guard opts.trustDialMode != .look else {
                throw AgentSessionRegistryError.invalidInput(
                    "Guard mode uses no folder. Leave out --permission guard to work in --cwd.")
            }
            opts.permissionMode = .fullAccess
        }
        opts.prompt = promptParts.joined(separator: " ")
        return opts
    }

    /// Maps a `--harness` value to one of Ohm's CLI harnesses; `auto` returns nil.
    public static func harnessKind(forFlag raw: String) throws -> HarnessKind? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "auto": return nil
        case "claude": return .claudeCode
        case "codex": return .codex
        case "acp", "antigravity", "agy": return .acp
        case "pi": return .pi
        default:
            throw AgentSessionRegistryError.invalidInput(
                "Invalid --harness '\(raw)' (expected auto|claude|codex|acp|pi)")
        }
    }

    public static func parseVault(_ args: [String]) throws -> OhmCLIVaultCommand {
        let usage = AgentSessionRegistryError.invalidInput(
            "Usage: ohm vault list [--origin <url>] [--json] | fill|totp|passkey [--tab <id>] --credential <id> [--json]"
        )
        guard let action = args.first?.lowercased() else { throw usage }
        var asJSON = false
        var origin: String?
        var tabID: UUID?
        var credentialID: UUID?
        var i = 1
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--json":
                asJSON = true
                i += 1
            case "--origin":
                guard i + 1 < args.count else { throw usage }
                origin = args[i + 1]
                i += 2
            case "--tab":
                guard i + 1 < args.count, let parsed = UUID(uuidString: args[i + 1]) else {
                    throw AgentSessionRegistryError.invalidInput("Invalid --tab UUID")
                }
                tabID = parsed
                i += 2
            case "--credential":
                guard i + 1 < args.count, let parsed = UUID(uuidString: args[i + 1]) else {
                    throw AgentSessionRegistryError.invalidInput("Invalid --credential UUID")
                }
                credentialID = parsed
                i += 2
            default:
                throw AgentSessionRegistryError.invalidInput("Unknown option '\(arg)' for `ohm vault \(action)`")
            }
        }
        switch action {
        case "list":
            return .list(origin: origin, asJSON: asJSON)
        case "fill":
            guard let credentialID else { throw usage }
            return .fill(tabID: tabID, credentialID: credentialID, asJSON: asJSON)
        case "totp":
            guard let credentialID else { throw usage }
            return .totp(tabID: tabID, credentialID: credentialID, asJSON: asJSON)
        case "passkey":
            guard let credentialID else { throw usage }
            return .passkey(tabID: tabID, credentialID: credentialID, asJSON: asJSON)
        default:
            throw usage
        }
    }

    public static func parseDurationSeconds(_ raw: String) -> TimeInterval? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasSuffix("ms"), let val = Double(trimmed.dropLast(2)), val > 0 {
            return val / 1000.0
        }
        if trimmed.hasSuffix("s"), let val = Double(trimmed.dropLast(1)), val > 0 {
            return val
        }
        if trimmed.hasSuffix("m"), let val = Double(trimmed.dropLast(1)), val > 0 {
            return val * 60.0
        }
        if trimmed.hasSuffix("h"), let val = Double(trimmed.dropLast(1)), val > 0 {
            return val * 3600.0
        }
        if let val = Double(trimmed), val > 0 {
            return val
        }
        return nil
    }
}

extension OhmCLIArgParser {
    /// Absolute, symlink-resolved path of the running executable, so a spawned harness can launch `ohm mcp`
    /// even when `ohm` was started by path and is not on `PATH`. Falls back to `"ohm"` (a `PATH` lookup).
    public static func currentExecutablePath() -> String {
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size) + 1)
        guard _NSGetExecutablePath(&buffer, &size) == 0 else { return "ohm" }
        let path = FileManager.default.string(withFileSystemRepresentation: buffer, length: strlen(buffer))
        guard path.hasPrefix("/") else { return "ohm" }
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }
}
