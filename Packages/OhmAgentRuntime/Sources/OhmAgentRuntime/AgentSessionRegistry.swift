import Darwin
import Foundation
import OhmCore

// MARK: - Types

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

    public var canonicalRootPath: String { Self.canonicalizeWithAncestors(rootDirectory).path }

    public func resolveURL(for rawPath: String, createRootIfNeeded: Bool) throws -> URL {
        guard !rawPath.isEmpty, !rawPath.contains("\0"), !rawPath.hasPrefix("~") else {
            throw ArtifactJailError.invalidPath(rawPath)
        }
        if rawPath.split(separator: "/", omittingEmptySubsequences: false).contains("..") {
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
            while rel.hasPrefix("./") { rel.removeFirst(2) }
            if rel.hasPrefix("artifacts/") { rel.removeFirst("artifacts/".count) }
            candidate =
                (rel.isEmpty || rel == "." || rel == "artifacts")
                ? canonicalRoot : canonicalRoot.appendingPathComponent(rel).standardizedFileURL
        }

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
        if full == rootPath { return "artifacts" }
        if full.hasPrefix(rootPath + "/") { return "artifacts/" + String(full.dropFirst(rootPath.count + 1)) }
        return resolvedURL.lastPathComponent
    }

    private static func canonicalizeWithAncestors(_ url: URL) -> URL {
        var tail: [String] = []
        var probe = url.standardizedFileURL
        let fm = FileManager.default
        while !fm.fileExists(atPath: probe.path) {
            let parent = probe.deletingLastPathComponent()
            if parent.path == probe.path { break }
            tail.append(probe.lastPathComponent)
            probe = parent
        }
        var resolved = probe.resolvingSymlinksInPath().standardizedFileURL
        for part in tail.reversed() { resolved = resolved.appendingPathComponent(part, isDirectory: false) }
        return resolved.standardizedFileURL
    }
}

public enum AgentSessionStatus: String, Sendable, Codable, Hashable, CaseIterable {
    case running, paused, completed, stopped, archived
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
        id: UUID = UUID(), title: String, harnessName: String, status: AgentSessionStatus = .running,
        createdAt: Date = Date(), updatedAt: Date = Date(), steeringInstructions: [String] = [],
        queuedPrompts: [String] = [], backgroundTabIDs: [UUID] = [], lastSummary: String? = nil
    ) {
        (self.id, self.title, self.harnessName, self.status) = (id, title, harnessName, status)
        (self.createdAt, self.updatedAt) = (createdAt, updatedAt)
        (self.steeringInstructions, self.queuedPrompts) = (steeringInstructions, queuedPrompts)
        (self.backgroundTabIDs, self.lastSummary) = (backgroundTabIDs, lastSummary)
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

// MARK: - Session Registry

/// Manages live and persisted agent sessions with lazy zero-I/O initialization
/// and strict Private Space zero-disk-I/O isolation.
public actor AgentSessionRegistry {
    // MARK: - Static Variables

    private static let isoDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private static let isoEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    public static var defaultDirectoryURL: URL {
        let base =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(
                "Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("Ohm/run/sessions", isDirectory: true)
    }

    // MARK: - Variables

    public nonisolated let directoryURL: URL
    public nonisolated let isPrivateSpace: Bool
    private var records: [UUID: AgentSessionRecord] = [:]
    private var loadedFromDisk = false
    private var storeFileURL: URL { directoryURL.appendingPathComponent("sessions.json", isDirectory: false) }

    // MARK: - Initializers

    public init(directoryURL: URL = AgentSessionRegistry.defaultDirectoryURL, isPrivateSpace: Bool = false) {
        self.directoryURL = directoryURL.standardizedFileURL
        self.isPrivateSpace = isPrivateSpace
    }

    // MARK: - Actions

    @discardableResult
    public func createSession(
        id: UUID = UUID(), title: String, harnessName: String, status: AgentSessionStatus = .running,
        backgroundTabIDs: [UUID] = [], lastSummary: String? = nil
    ) throws -> AgentSessionRecord {
        loadIfNeeded()
        let now = Date()
        let record = AgentSessionRecord(
            id: id, title: title, harnessName: harnessName, status: status, createdAt: now, updatedAt: now,
            backgroundTabIDs: backgroundTabIDs, lastSummary: lastSummary)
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
        if let exact = UUID(uuidString: raw) { return exact }
        loadIfNeeded()
        let lowered = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lowered.isEmpty else { return nil }
        let matches = records.keys.filter { $0.uuidString.lowercased().hasPrefix(lowered) }
        return matches.count == 1 ? matches.first : nil
    }

    @discardableResult
    public func resume(id: UUID, prompt: String? = nil) throws -> AgentSessionRecord {
        try update(id: id) { record in
            record.status = .running
            if let trimmed = prompt?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                record.queuedPrompts.append(trimmed)
            }
        }
    }

    @discardableResult
    public func steer(id: UUID, instruction: String) throws -> AgentSessionRecord {
        let trimmed = try nonEmpty(instruction, message: "Steering instruction cannot be empty")
        return try update(id: id) { $0.steeringInstructions.append(trimmed) }
    }

    @discardableResult
    public func queue(id: UUID, prompt: String) throws -> AgentSessionRecord {
        let trimmed = try nonEmpty(prompt, message: "Queued prompt cannot be empty")
        return try update(id: id) { $0.queuedPrompts.append(trimmed) }
    }

    @discardableResult
    public func stop(id: UUID, summary: String? = nil) throws -> AgentSessionRecord {
        try setStatus(id, .stopped, summary: summary)
    }

    @discardableResult
    public func complete(id: UUID, summary: String? = nil) throws -> AgentSessionRecord {
        try setStatus(id, .completed, summary: summary)
    }

    @discardableResult
    public func archive(id: UUID) throws -> AgentSessionRecord { try setStatus(id, .archived) }

    @discardableResult
    public func delete(id: UUID) throws -> Bool {
        loadIfNeeded()
        guard records.removeValue(forKey: id) != nil else { return false }
        try persistIfAllowed()
        return true
    }

    // MARK: - Persistence

    private func setStatus(
        _ id: UUID, _ status: AgentSessionStatus, summary: String? = nil
    ) throws -> AgentSessionRecord {
        try update(id: id) { record in
            record.status = status
            if let summary { record.lastSummary = summary }
        }
    }

    private func update(id: UUID, _ mutate: (inout AgentSessionRecord) -> Void) throws -> AgentSessionRecord {
        loadIfNeeded()
        guard var record = records[id] else { throw AgentSessionRegistryError.sessionNotFound(id) }
        mutate(&record)
        record.updatedAt = Date()
        records[id] = record
        try persistIfAllowed()
        return record
    }

    private func nonEmpty(_ raw: String, message: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AgentSessionRegistryError.invalidInput(message) }
        return trimmed
    }

    private func loadIfNeeded() {
        guard !loadedFromDisk else { return }
        loadedFromDisk = true
        guard !isPrivateSpace, FileManager.default.fileExists(atPath: storeFileURL.path),
            let data = try? Data(contentsOf: storeFileURL),
            let list = try? Self.isoDecoder.decode([AgentSessionRecord].self, from: data)
        else { return }
        for item in list { records[item.id] = item }
    }

    private func persistIfAllowed() throws {
        guard !isPrivateSpace else { return }
        let fm = FileManager.default
        if !fm.fileExists(atPath: directoryURL.path) {
            try fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            _ = chmod(directoryURL.path, 0o700)
        }
        let sorted = records.values.sorted { $0.createdAt < $1.createdAt }
        try Self.isoEncoder.encode(sorted).write(to: storeFileURL, options: .atomic)
        _ = chmod(storeFileURL.path, 0o600)
    }
}

// MARK: - CLI Types

public enum OhmCLITopRoute: Sendable, Equatable {
    case usage
    case help(String?)
    case unknownOption(String)
    case missingValue(String)
    case subcommand(String, [String])
    case openURL(URL)
    case execPrompt([String])
}

public struct OhmLiveTarget: Sendable, Equatable {
    public var socketPath: String?
    public var nonce: String?
    public var chatID: UUID?
    public var spaceID: UUID?
    public var device: String?

    public init(
        socketPath: String? = nil, nonce: String? = nil, chatID: UUID? = nil, spaceID: UUID? = nil,
        device: String? = nil
    ) {
        (self.socketPath, self.nonce, self.chatID, self.spaceID, self.device) = (
            socketPath, nonce, chatID, spaceID, device
        )
    }

    public var isSpecified: Bool { socketPath != nil || nonce != nil }
}

public struct OhmCLIExecOptions: Sendable, Equatable {
    public var model: String?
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
    case install(target: String?, force: Bool)
    case uninstall(target: String?)
    case status(asJSON: Bool)
}

public struct OhmCLIBrowseScript: Sendable, Equatable {
    public enum Source: Sendable, Equatable {
        case code(String)
        case file(String)
        case stdin
    }

    public var source: Source
    public var closesTabs: Bool

    public init(source: Source, closesTabs: Bool = false) {
        (self.source, self.closesTabs) = (source, closesTabs)
    }

    public func wrapped(_ code: String) -> String { closesTabs ? "closeTabsOnExit(); " + code : code }

    public static func splitReply(_ reply: String) -> (logs: String?, valueJSON: String) {
        guard let end = reply.lastIndex(of: "\n") else { return (nil, reply) }
        return (String(reply[..<end]), String(reply[reply.index(after: end)...]))
    }
}

public struct OhmCLIREPLScript: Sendable, Equatable {
    public var code: String
    public var keepsTabs: Bool

    /// What runs in Ohm, which reads the option as the script's first call.
    public var wrapped: String { keepsTabs ? "keepTabsOnExit(); " + code : code }
}

public struct OhmCLIComputerCommand: Sendable, Equatable {
    public let action: BrowserComputerAction
    public let arguments: [String: JSONValue]

    public init(action: BrowserComputerAction, arguments: [String: JSONValue] = [:]) {
        (self.action, self.arguments) = (action, arguments)
    }

    public var toolArguments: [String: Any] {
        var out = (OhmJSON.object(arguments) as? [String: Any]) ?? [:]
        out["action"] = action.rawValue
        if action == .tree { out["nodes"] = true }
        if action == .screenshot { out["picture"] = true }
        return out
    }
}

// MARK: - CLI Argument Parser

public enum OhmCLIArgParser {
    private static let jsonDecoder = JSONDecoder()
    public static let knownSubcommands: Set<String> = [
        "guide", "skills", "memory", "activity", "doctor", "session", "repl", "mcp", "connect", "exec", "status",
        "console", "network", "inspect", "tabs", "open", "close", "eval", "read", "navigate", "ask", "thread", "browse",
        "snapshot", "act", "screenshot",
        "devices", "sync", "adblock", "service", "computer", "sign-in", "space", "device", "schedule",
    ]
    private static let execValueFlags: Set<String> = [
        "--model", "--harness", "--effort", "--speed", "--timeout", "--permission", "--cwd", "--folder", "--space",
    ]
    private static let execSwitchFlags: Set<String> = ["--json", "--incognito"]
    private static let liveTargetFlags: Set<String> = ["--socket", "--nonce", "--chat", "--home-space", "--device"]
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
    private static let effortMap: [String: (HarnessReasoningEffort, ModelTier)] = [
        "off": (.off, .fast), "none": (.off, .fast), "minimal": (.minimal, .fast), "low": (.low, .fast),
        "medium": (.medium, .auto), "high": (.high, .smart), "xhigh": (.xhigh, .best),
        "max": (.max, .best), "ultrabrowse": (.max, .best),
    ]
    private static let permissionMap: [String: (TrustDialMode, Bool)] = [
        "ask": (.ask, false), "guard": (.look, false), "look": (.look, false),
        "full-access": (.handsFree, true), "hands-free": (.handsFree, false), "handsfree": (.handsFree, false),
    ]
    private static let pageKindMap = ["--pin": "pinned", "--save": "saved", "--open": "open"]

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
                case "--device": target.device = args[i + 1]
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

    public static func routeTopLevel(
        _ args: [String], liveTargetGiven: Bool = false, stdinIsTTY: Bool = true
    ) -> OhmCLITopRoute {
        guard let first = args.first else {
            return liveTargetGiven ? .subcommand(stdinIsTTY ? "status" : "mcp", []) : .usage
        }
        if let dangling = args.first(where: liveTargetFlags.contains) { return .missingValue(dangling) }
        if first == "help" || args.contains("--help") || args.contains("-h") {
            let named = (first == "help" ? args.dropFirst().first : first).flatMap {
                knownSubcommands.contains($0) ? $0 : nil
            }
            return .help(named)
        }
        if knownSubcommands.contains(first) { return .subcommand(first, Array(args.dropFirst())) }
        if first.hasPrefix("-"), !execValueFlags.contains(first), !execSwitchFlags.contains(first) {
            return .unknownOption(first)
        }
        if first.contains("://"), let url = normalizedOpenURL(first) { return .openURL(url) }
        return .execPrompt(args)
    }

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
        let usage = invalid(
            "Usage: ohm skills install [--auto] [--target <name>] [--force] | uninstall [--target <name>] | status [--json]"
        )
        guard let sub = args.first else { throw usage }
        let rest = Array(args.dropFirst())
        switch sub {
        case "install":
            if rest.isEmpty || rest == ["--auto"] { return .installAuto }
            var target: String?
            var force = false
            var i = 0
            while i < rest.count {
                switch rest[i] {
                case "--auto":
                    i += 1
                case "--force":
                    force = true
                    i += 1
                case "--target":
                    guard i + 1 < rest.count, !rest[i + 1].hasPrefix("-") else { throw usage }
                    target = rest[i + 1]
                    i += 2
                default:
                    throw usage
                }
            }
            return .install(target: target, force: force)
        case "uninstall":
            if rest.isEmpty { return .uninstall(target: nil) }
            if rest.count == 2, rest[0] == "--target", !rest[1].hasPrefix("-") {
                return .uninstall(target: rest[1])
            }
            throw usage
        case "status":
            if rest.isEmpty { return .status(asJSON: false) }
            if rest == ["--json"] { return .status(asJSON: true) }
            throw usage
        default:
            throw usage
        }
    }

    public static func parseSpace(
        _ args: [String], in directory: String = FileManager.default.currentDirectoryPath
    ) throws -> [String: Any] {
        let args = args.filter { $0 != "--json" }
        guard let space = args.first else { return [:] }
        let usage = invalid("Run `ohm space --help` for usage.")
        guard !space.hasPrefix("--") else { throw usage }
        func path(_ raw: String) -> String {
            URL(
                filePath: (raw as NSString).expandingTildeInPath,
                relativeTo: URL(filePath: directory, directoryHint: .isDirectory)
            ).standardizedFileURL.path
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
            case "--name", "--symbol", "--color", "--note": setup[String(flag.dropFirst(2))] = value
            case "--folder": folder = value
            case "--pin", "--save", "--open":
                guard let kind = pageKindMap[flag] else { throw usage }
                let isFile =
                    !value.contains("://")
                    && ("./~".contains(value.first ?? " ") || FileManager.default.fileExists(atPath: path(value)))
                var page: [String: Any] = ["url": isFile ? path(value) : value, "as": kind]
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

    public static func parseREPL(_ args: [String]) throws -> OhmCLIREPLScript {
        let code = args.filter { $0 != "--keep-tab" }
        let script = OhmCLIREPLScript(code: code.joined(separator: " "), keepsTabs: code.count < args.count)
        guard !script.code.isEmpty else { throw invalid("Usage: ohm repl [--keep-tab] <js-code>") }
        return script
    }

    public static func parseBrowse(_ args: [String]) throws -> OhmCLIBrowseScript {
        let usage = invalid(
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
            default: throw usage
            }
        }
        return script
    }

    public static func parseComputer(_ args: [String]) throws -> OhmCLIComputerCommand {
        guard let action = args.first.flatMap(BrowserComputerAction.init(rawValue:)) else {
            let actions = BrowserComputerAction.allCases.map(\.rawValue).joined(separator: "|")
            throw invalid("Usage: ohm computer <\(actions)> [flags]")
        }
        var arguments: [String: JSONValue] = [:]
        var i = 1
        while i < args.count {
            let flag = args[i]
            guard i + 1 < args.count else { throw invalid("Missing value for \(flag)") }
            let value = args[i + 1]
            if let name = computerStringFlags[flag] {
                arguments[name] = .string(value)
            } else if let name = computerNumberFlags[flag] {
                guard let number = Double(value) else {
                    throw invalid("Invalid \(flag) '\(value)' (expected a number)")
                }
                arguments[name] = .number(number)
            } else if flag == "--modifiers" {
                arguments["modifiers"] = .array(
                    value.split(whereSeparator: { $0 == "," || $0 == "+" }).map { .string(String($0)) })
            } else if let name = computerSwitchFlags[flag] {
                arguments[name] = .bool(value == "true")
            } else if flag == "--steps" {
                guard let steps = try? jsonDecoder.decode(JSONValue.self, from: Data(value.utf8)) else {
                    throw invalid("Invalid --steps (expected a JSON array)")
                }
                arguments["steps"] = steps
            } else {
                throw invalid("Unknown option '\(flag)'")
            }
            i += 2
        }
        return OhmCLIComputerCommand(action: action, arguments: try action.validatedArguments(arguments))
    }

    public static func parseExec(_ args: [String]) throws -> OhmCLIExecOptions {
        var opts = OhmCLIExecOptions()
        var promptParts: [String] = []
        var usesCurrentFolder = false
        var endOfFlags = false
        var i = 0
        func requireValue(_ flag: String) throws -> String {
            guard i + 1 < args.count else { throw invalid("Missing value for \(flag)") }
            defer { i += 2 }
            return args[i + 1]
        }
        while i < args.count {
            let arg = args[i]
            if endOfFlags {
                promptParts.append(arg)
                i += 1
                continue
            }
            switch arg {
            case "--":
                endOfFlags = true
                i += 1
            case "--model": opts.model = try requireValue(arg)
            case "--harness": opts.harness = try harnessKind(forFlag: try requireValue(arg))
            case "--effort":
                let value = try requireValue(arg)
                let raw = normalized(value)
                opts.effortLabel = raw
                guard let mapped = effortMap[raw] else {
                    throw invalid(
                        "Invalid --effort '\(value)' (expected off|minimal|low|medium|high|xhigh|max|ultrabrowse)")
                }
                (opts.effort, opts.modelTier) = mapped
            case "--speed":
                let value = try requireValue(arg)
                switch normalized(value) {
                case "default", "standard": opts.fastMode = false
                case "fast": opts.fastMode = true
                default: throw invalid("Invalid --speed '\(value)' (expected default|fast)")
                }
            case "--timeout":
                let value = try requireValue(arg)
                guard let seconds = parseDurationSeconds(value) else { throw invalid("Invalid --timeout '\(value)'") }
                opts.timeoutSeconds = seconds
            case "--permission":
                let value = try requireValue(arg)
                guard let mapped = permissionMap[normalized(value)] else {
                    throw invalid("Invalid --permission '\(value)' (expected ask|guard|full-access)")
                }
                opts.trustDialMode = mapped.0
                if mapped.1 { usesCurrentFolder = true }
            case "--cwd", "--folder":
                let value = try requireValue(arg)
                guard !value.isEmpty else { throw invalid("Missing value for \(arg)") }
                opts.workingDirectoryPath = value
            case "--space": opts.space = try requireValue(arg)
            case "--json":
                opts.asJSON = true
                i += 1
            case "--incognito":
                opts.isPrivate = true
                i += 1
            default:
                if arg.hasPrefix("-"), arg != "-" {
                    throw invalid("Unknown option '\(arg)'")
                }
                promptParts.append(arg)
                i += 1
            }
        }
        if usesCurrentFolder, opts.workingDirectoryPath == nil { opts.workingDirectoryPath = "." }
        opts.permissionMode = HarnessPermissionMode(
            AgentPermissions(mode: opts.trustDialMode).folder(
                opts.workingDirectoryPath != nil, isPrivateSpace: opts.isPrivate))
        opts.prompt = promptParts.joined(separator: " ")
        return opts
    }

    public static func harnessKind(forFlag raw: String) throws -> HarnessKind? {
        switch normalized(raw) {
        case "auto": nil
        case "claude": .claudeCode
        case "codex": .codex
        case "acp", "antigravity", "agy": .acp
        case "pi": .pi
        default: throw invalid("Invalid --harness '\(raw)' (expected auto|claude|codex|acp|pi)")
        }
    }

    public static func parseSignIn(_ args: [String]) throws -> [String: String] {
        var arguments: [String: String] = [:]
        var rest = args[...]
        while let option = rest.popFirst() {
            guard let name = ["--tab": "tabID", "--account": "account"][option], let value = rest.popFirst(),
                name != "tabID" || UUID(uuidString: value) != nil
            else { throw invalid("Usage: ohm sign-in [--tab <id>] [--account <name>]") }
            arguments[name] = value
        }
        return arguments
    }

    public static func parseDurationSeconds(_ raw: String) -> TimeInterval? {
        let trimmed = normalized(raw)
        guard !trimmed.isEmpty else { return nil }
        for (suffix, multiplier) in [("ms", 0.001), ("s", 1.0), ("m", 60.0), ("h", 3600.0)] {
            if trimmed.hasSuffix(suffix) {
                guard let val = Double(trimmed.dropLast(suffix.count)), val > 0 else { return nil }
                return val * multiplier
            }
        }
        guard let val = Double(trimmed), val > 0 else { return nil }
        return val
    }

    /// Symlink-resolved path of the running executable, falling back to `"ohm"`.
    public static func currentExecutablePath() -> String {
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size) + 1)
        guard _NSGetExecutablePath(&buffer, &size) == 0 else { return "ohm" }
        let path = FileManager.default.string(withFileSystemRepresentation: buffer, length: strlen(buffer))
        guard path.hasPrefix("/") else { return "ohm" }
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    private static func normalized(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func invalid(_ message: String) -> AgentSessionRegistryError { .invalidInput(message) }
}
