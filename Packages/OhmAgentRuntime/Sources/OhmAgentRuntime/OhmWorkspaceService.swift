import CryptoKit
import Darwin
import Foundation
import Synchronization

// MARK: - Types

/// One mid-turn question to the user before the agent first writes to (or runs commands in) a folder Ohm has not
/// authorized for this thread.
public struct WorkspaceApprovalRequest: Sendable, Equatable {
    public enum Kind: String, Sendable, Equatable, Codable {
        /// A known existing folder: "Make these changes in ~/Desktop/hack?"
        case confirmCandidate
        /// No folder is known yet: the user picks one.
        case chooseFolder
    }

    public let requestID: UUID
    public let kind: Kind
    /// The canonical candidate folder for `.confirmCandidate`; nil for `.chooseFolder`.
    public let candidatePath: String?
    public let actionSummary: String
    public let toolName: String

    public init(requestID: UUID = UUID(), kind: Kind, candidatePath: String?, actionSummary: String, toolName: String) {
        self.requestID = requestID
        self.kind = kind
        self.candidatePath = candidatePath
        self.actionSummary = actionSummary
        self.toolName = toolName
    }
}

public struct WorkspaceApprovalDecision: Sendable, Equatable {
    public let allowed: Bool
    /// The folder the user picked instead ("Choose another…" or the folder picker).
    public let chosenWorkspacePath: String?

    public init(allowed: Bool, chosenWorkspacePath: String? = nil) {
        self.allowed = allowed
        self.chosenWorkspacePath = chosenWorkspacePath
    }
}

/// Fired whenever a thread binds a workspace folder, so the host can show and persist it.
public struct WorkspaceBindingEvent: Sendable, Equatable {
    public let path: String
    public let created: Bool

    public init(path: String, created: Bool) {
        self.path = path
        self.created = created
    }
}

/// Which file a path named: its device and inode, never its name.
public struct FileIdentity: Sendable, Equatable, Hashable, Codable {
    public let device: Int32
    public let inode: UInt64

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
    }
}

/// What a file looked like when the agent last read or wrote it, taken from the one descriptor that read it.
public struct FileFingerprint: Sendable, Equatable, Codable {
    /// The file and the version of it: identity, modification time, and size.
    public struct Version: Sendable, Equatable, Codable {
        public let identity: FileIdentity
        public let mtimeSeconds: Int
        public let mtimeNanoseconds: Int
        public let size: Int64

        init(_ info: stat) {
            identity = FileIdentity(info)
            mtimeSeconds = info.st_mtimespec.tv_sec
            mtimeNanoseconds = info.st_mtimespec.tv_nsec
            size = Int64(info.st_size)
        }
    }

    public let version: Version
    /// SHA-256 of the first `OhmWorkspaceService.maxReadBytes` bytes: the whole file unless `truncated`.
    public let sha256: String
    public let truncated: Bool

    /// `bytes` is what was read from the file, up to one byte past `maxReadBytes` so truncation shows.
    init(_ info: stat, bytes: Data) {
        version = Version(info)
        let digest = SHA256.hash(data: bytes.prefix(OhmWorkspaceService.maxReadBytes))
        sha256 = digest.map { String(format: "%02x", $0) }.joined()
        truncated = bytes.count > OhmWorkspaceService.maxReadBytes
    }
}

/// Folders the user has allowed agents to change on this Mac.
public protocol WorkspaceApprovalStore: Sendable {
    func approvedPaths() -> Set<String>
    func approve(_ path: String)
}

extension WorkspaceApprovalStore {
    public func isApproved(_ canonicalPath: String) -> Bool { approvedPaths().contains(canonicalPath) }
}

/// The default store, in UserDefaults `ohm.workspace.approvedPaths`.
public struct UserDefaultsWorkspaceApprovalStore: WorkspaceApprovalStore {
    public static let key = "ohm.workspace.approvedPaths"
    private let suiteName: String?

    public init(suiteName: String? = nil) {
        self.suiteName = suiteName
    }

    private var defaults: UserDefaults { suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    public func approvedPaths() -> Set<String> {
        Set(defaults.stringArray(forKey: Self.key) ?? [])
    }

    public func approve(_ path: String) {
        var paths = approvedPaths()
        guard paths.insert(path).inserted else { return }
        defaults.set(paths.sorted(), forKey: Self.key)
    }
}

/// A process-local store for tests and ephemeral hosts.
public final class InMemoryWorkspaceApprovalStore: WorkspaceApprovalStore {
    private let paths: Mutex<Set<String>>

    public init(_ paths: Set<String> = []) {
        self.paths = Mutex(paths)
    }

    public func approvedPaths() -> Set<String> { paths.withLock { $0 } }
    public func approve(_ path: String) { paths.withLock { _ = $0.insert(path) } }
}

public enum WorkspaceError: Error, Sendable, Equatable, CustomStringConvertible {
    case invalidName(String)
    case invalidArguments(String)
    case notADirectory(String)
    case sensitiveLocation(String)
    case noWorkspace
    case outsideWorkspace(String)
    case symlinkRefused(String)
    case notFound(String)
    case writeCancelled
    case cancelled
    case conflict
    case deletedSinceRead
    case readBeforeOverwrite(String)
    case workspaceReplaced(String)
    case existingProjectNotFound
    case sandboxUnavailable
    case oldTextNotFound
    case oldTextAmbiguous(Int)
    case io(String)

    public var description: String {
        switch self {
        case .invalidName(let name): "Invalid folder name: \(name)"
        case .invalidArguments(let message): message
        case .notADirectory(let path): "Not an existing folder: \(path)"
        case .sensitiveLocation(let path): "Refusing to treat \(path) as a project folder."
        case .noWorkspace: "No workspace folder yet; call workspace_locate or workspace_create first."
        case .outsideWorkspace(let path): "Path escapes the workspace folder: \(path)"
        case .symlinkRefused(let path):
            "Path escapes the workspace folder through a symlink, which is never followed: \(path)"
        case .notFound(let path): "No such file in the workspace: \(path)"
        case .writeCancelled: "Write cancelled: no authorized workspace folder."
        case .cancelled: "Cancelled."
        case .conflict: "Conflict: file changed on disk since last read; re-read before replacing."
        case .deletedSinceRead: "Conflict: file was deleted on disk since last read."
        case .readBeforeOverwrite(let path):
            "Read \(path) with workspace_read (or pass expectedSha256) before overwriting it."
        case .workspaceReplaced(let path): "The workspace folder \(path) was moved or replaced; locate it again."
        case .existingProjectNotFound:
            "The existing-project lookup found no folder, so workspace_create won't make a new one in its place. "
                + "Let the user choose their existing folder: call workspace_locate with chooseFolderIfMissing: true, "
                + "or workspace_write / workspace_run, which ask them."
        case .sandboxUnavailable: "workspace_run needs /usr/bin/sandbox-exec, which isn't available; nothing was run."
        case .oldTextNotFound: "oldText was not found in the file; re-read it and retry."
        case .oldTextAmbiguous(let count): "oldText matches \(count) places; include more surrounding text."
        case .io(let message): message
        }
    }
}

public struct WorkspaceCreateResult: Sendable, Equatable, Codable {
    public let path: String
    public let name: String
    public let created: Bool
}

public struct WorkspaceCandidate: Sendable, Equatable, Codable {
    public let path: String
    public let name: String
    public let hasGit: Bool
    public let branch: String?
    public let remote: String?
    public let isPreviouslyApproved: Bool
    public let requiresWriteConfirmation: Bool
    public let score: Int
}

public struct WorkspaceLocateResult: Sendable, Equatable, Codable {
    public let candidates: [WorkspaceCandidate]
    /// The thread's bound folder after this call (set when `explicitPath` named an approved folder, or the user
    /// chose one through `chooseFolderIfMissing`).
    public let boundPath: String?
    /// The search for an existing project found nothing; `workspace_create` is refused until a folder is bound.
    public let unresolvedExistingLookup: Bool
}

public struct WorkspaceListEntry: Sendable, Equatable, Codable {
    public let name: String
    public let relativePath: String
    public let isDirectory: Bool
    /// Symlinks are listed but never followed, read, or written through.
    public let isSymlink: Bool
    public let size: Int64?
}

public struct WorkspaceListResult: Sendable, Equatable, Codable {
    public let root: String
    public let path: String
    public let entries: [WorkspaceListEntry]
    public let truncated: Bool
}

public struct WorkspaceReadResult: Sendable, Equatable, Codable {
    public let path: String
    public let relativePath: String
    public let content: String
    public let sha256: String
    public let lineCount: Int
    public let truncated: Bool
}

public struct WorkspaceWriteResult: Sendable, Equatable, Codable {
    public let path: String
    public let relativePath: String
    public let sha256: String
    public let bytes: Int
    public let created: Bool
}

public struct WorkspaceRunResult: Sendable, Equatable, Codable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
    public let timedOut: Bool
    public let outputTruncated: Bool
    public let workingDirectory: String
}

/// Host-enforced workspace for one Ask thread. Agents discover and read folders freely, create new project folders
/// without asking, and must pass one user approval before the first write or command in a folder this thread hasn't
/// established. Every file operation walks from a descriptor pinned to the folder one `openat(O_NOFOLLOW)` step at a
/// time, so `..` and symlinks can't escape it and a swapped path can't redirect it; writes fail instead of clobbering
/// a file that changed since the agent read it; and commands run inside a Seatbelt sandbox confined to the folder.
public actor OhmWorkspaceService {
    // MARK: - Static Variables

    public static let projectsRootDefaultsKey = "ohm.workspace.projectsRoot"
    public static let maxReadBytes = 512 * 1024
    public static let maxRunOutputBytes = 64 * 1024
    public static let defaultRunTimeout: Double = 30
    public static let maxRunTimeout: Double = 3_600
    static let sandboxExecutable = "/usr/bin/sandbox-exec"
    static let maxCandidates = 8
    static let maxScanDepth = 3
    static let maxScannedDirectories = 5000
    static let skippedDirectoryNames: Set<String> = [
        "node_modules", ".build", "DerivedData", "Pods", "build", "dist", "target", "Library", ".git",
    ]
    /// Credential folders and files that no workspace tool lists, reads, or writes, at any depth.
    static let secretNames: Set<String> = [
        ".ssh", ".aws", ".gnupg", ".netrc", ".docker", ".kube", ".azure", ".password-store",
    ]
    /// System folders that are never a project folder, nor contain one.
    static let systemRoots = [
        "/System", "/usr", "/bin", "/sbin", "/etc", "/private/etc", "/dev", "/Library", "/var/db", "/private/var/db",
        "/cores", "/Applications",
    ]
    /// Shared top-level folders that are never a project folder themselves.
    static let sharedRoots: Set<String> = [
        "/private", "/private/var", "/private/tmp", "/private/var/folders", "/tmp", "/var", "/Volumes", "/Users",
    ]

    // MARK: - Variables

    public let projectsRoot: URL
    public let searchRoots: [URL]
    private let approvalStore: any WorkspaceApprovalStore
    private let homeDirectory: URL
    var homePath: String { Self.canonicalPath(homeDirectory.path) ?? homeDirectory.path }

    public private(set) var boundWorkspaceURL: URL?
    /// The bound folder's device and inode when it was bound; every operation fails closed if the path stops
    /// naming that folder.
    public private(set) var boundWorkspaceIdentity: FileIdentity?
    public private(set) var isWriteAuthorized = false
    /// Set when a search for an existing project found nothing, so `workspace_create` can't silently substitute
    /// a new folder; cleared once a folder is bound.
    public private(set) var unresolvedExistingLookup = false
    public private(set) var fileSnapshots: [String: FileFingerprint] = [:]
    /// Folders surfaced by `workspace_locate` during this session, which may be read without prior approval.
    private var locatedCandidatePaths: Set<String> = []

    // MARK: - Initializers

    public init(
        projectsRoot: URL? = nil,
        searchRoots: [URL]? = nil,
        approvalStore: any WorkspaceApprovalStore = UserDefaultsWorkspaceApprovalStore(),
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        let home = homeDirectory.standardizedFileURL
        let configured = UserDefaults.standard.string(forKey: Self.projectsRootDefaultsKey)
            .map { URL(fileURLWithPath: (($0 as NSString).expandingTildeInPath), isDirectory: true) }
            .flatMap { Self.isDirectory($0.path) ? $0 : nil }
        let defaultRoot = home.appendingPathComponent("Ohm/Workspaces", isDirectory: true)
        let root = projectsRoot ?? configured ?? defaultRoot
        self.projectsRoot = root
        self.searchRoots =
            searchRoots ?? [root, defaultRoot]
            + ["Projects", "Developer", "Code", "src", "Desktop", "Documents"]
            .map { home.appendingPathComponent($0, isDirectory: true) }
        self.approvalStore = approvalStore
        self.homeDirectory = home
    }

    // MARK: - Binding

    /// Starts this thread bound and authorized to a folder the host persisted for it, or clears the binding for nil.
    /// The folder must pass the same policy as any project folder and already be approved on this Mac, so a path
    /// from elsewhere (a paired device, a stale thread) can never authorize itself. Returns the bound folder.
    @discardableResult
    public func setPreboundWorkspace(_ path: String?) -> URL? {
        clearBinding()
        unresolvedExistingLookup = false
        guard let path = path.flatMap(Self.nonEmpty), let canonical = try? candidateDirectory(path),
            approvalStore.isApproved(canonical), (try? bind(canonical)) != nil
        else {
            return nil
        }
        return boundWorkspaceURL
    }

    /// Validates and records a folder explicitly selected by the user (e.g. via `NSOpenPanel`) so subsequent turns
    /// bind immediately without silently rejecting it. Returns the canonical path, or nil if invalid or sensitive.
    public func approveUserSelectedFolder(_ rawPath: String) -> String? {
        guard let canonical = try? candidateDirectory(rawPath) else { return nil }
        approvalStore.approve(canonical)
        return canonical
    }

    /// The folder a new chat is to work in, and whether the person let agents work there before.
    func folderForChat(_ path: String) throws -> (path: String, isApproved: Bool) {
        let canonical = try candidateDirectory(path)
        return (canonical, approvalStore.isApproved(canonical))
    }

    /// Asks once, as before the first write in a folder, whether a new chat may work in `path`. Answers the folder the
    /// person allowed, and leaves this thread's own as it is.
    func askForChatFolder(_ path: String, context: AgentPolicyContext) async throws -> String {
        let chosen = try await askForFolder(
            known: path, toolName: "browser_spaces", summary: "Let a new chat work in \(abbreviateHome(path))?",
            context: context)
        approvalStore.approve(chosen)
        return chosen
    }

    // MARK: - Create

    public func create(name rawName: String, context: AgentPolicyContext) async throws -> WorkspaceCreateResult {
        guard !unresolvedExistingLookup else { throw WorkspaceError.existingProjectNotFound }
        let name = try Self.sanitizedFolderName(rawName)
        do {
            try FileManager.default.createDirectory(at: projectsRoot, withIntermediateDirectories: true)
        } catch {
            throw WorkspaceError.io("Could not create \(projectsRoot.path): \(error.localizedDescription)")
        }
        guard let parent = Self.canonicalPath(projectsRoot.path) else {
            throw WorkspaceError.notADirectory(projectsRoot.path)
        }
        try validateAllowedPath(canonicalPath: parent, raw: projectsRoot.path)
        let parentDirectory = try Self.openDirectory(parent)
        for attempt in 1...100 {
            let folderName = attempt == 1 ? name : "\(name)-\(attempt)"
            // mkdirat is exclusive: an existing folder of that name is never reused or overwritten.
            if mkdirat(parentDirectory.fd, folderName, 0o755) == 0 {
                let path = parent + "/" + folderName
                try bind(path)
                approvalStore.approve(path)
                await context.onWorkspaceBound?(WorkspaceBindingEvent(path: path, created: true))
                return WorkspaceCreateResult(path: path, name: folderName, created: true)
            }
            guard errno == EEXIST else {
                throw WorkspaceError.io("Could not create \(folderName) in \(parent): \(Self.errorText())")
            }
        }
        throw WorkspaceError.io("Too many folders named \(name) in \(parent)")
    }

    // MARK: - Locate

    /// Finds candidate project folders without changing anything. A search that finds nothing clears the thread's
    /// binding, so a later write can't land in a stale folder, and blocks `workspace_create` until a folder is
    /// bound; with `chooseFolderIfMissing` it asks the user to choose their folder right away.
    public func locate(
        query: String?, explicitPath: String?, gitRemote: String?, branch: String?, filename: String?,
        chooseFolderIfMissing: Bool = false, context: AgentPolicyContext
    ) async throws -> WorkspaceLocateResult {
        if let explicitPath = explicitPath.flatMap(Self.nonEmpty) {
            let canonical = try candidateDirectory(explicitPath)
            let isApproved = approvalStore.isApproved(canonical)
            if isApproved, boundWorkspaceURL?.path != canonical || !isWriteAuthorized {
                try bind(canonical)
                await context.onWorkspaceBound?(WorkspaceBindingEvent(path: canonical, created: false))
            }
            let info = gitInfo(at: canonical)
            let candidate = WorkspaceCandidate(
                path: canonical, name: (canonical as NSString).lastPathComponent, hasGit: info.hasGit,
                branch: info.branch, remote: info.remote, isPreviouslyApproved: isApproved,
                requiresWriteConfirmation: !isApproved && !isAuthorizedRoot(canonical), score: 1000)
            return locateResult([candidate])
        }

        let matcher = CandidateMatcher(
            query: query.flatMap(Self.nonEmpty), gitRemote: gitRemote.flatMap(Self.nonEmpty),
            branch: branch.flatMap(Self.nonEmpty),
            filename: try filename.flatMap(Self.nonEmpty).map(Self.probeComponents))
        let candidates = search(matcher)
        guard candidates.isEmpty else { return locateResult(candidates) }

        clearBinding()
        unresolvedExistingLookup = true
        guard chooseFolderIfMissing else { return locateResult([]) }
        do {
            let chosen = try await requestFolder(known: nil, toolName: "workspace_locate", context: context)
            await context.onWorkspaceBound?(WorkspaceBindingEvent(path: chosen, created: false))
        } catch WorkspaceError.writeCancelled {
            // The user declined to choose: stay unbound and unresolved.
        }
        return locateResult([])
    }

    /// The folders here that are checkouts of what `remote` is.
    public func checkouts(of remote: String?) -> [String] {
        guard let remote, let place = WorkspaceFolderFacts.hosted(remote) else { return [] }
        return search(CandidateMatcher(query: nil, gitRemote: remote, branch: nil, filename: nil))
            .filter { $0.remote.flatMap(WorkspaceFolderFacts.hosted) == place }.map(\.path)
    }

    private func locateResult(_ candidates: [WorkspaceCandidate]) -> WorkspaceLocateResult {
        for candidate in candidates { locatedCandidatePaths.insert(candidate.path) }
        return WorkspaceLocateResult(
            candidates: candidates, boundPath: boundWorkspaceURL?.path,
            unresolvedExistingLookup: unresolvedExistingLookup)
    }

    /// Breadth-first over the search roots, ranking every allowed folder the matcher accepts.
    private func search(_ matcher: CandidateMatcher) -> [WorkspaceCandidate] {
        let approved = approvalStore.approvedPaths()
        var scored: [(candidate: WorkspaceCandidate, modified: Date)] = []
        var visited: Set<String> = []
        var budget = Self.maxScannedDirectories
        for root in searchRoots {
            guard let canonicalRoot = Self.canonicalPath(root.path), Self.isDirectory(canonicalRoot) else { continue }
            var queue: [(path: String, depth: Int)] = [(canonicalRoot, 0)]
            var head = 0
            while head < queue.count, budget > 0 {
                let (path, depth) = queue[head]
                head += 1
                guard visited.insert(path).inserted else { continue }
                budget -= 1
                let info = gitInfo(at: path)
                let isApproved = approved.contains(path)
                if (try? validateAllowedPath(canonicalPath: path, raw: path)) != nil,
                    let score = matcher.score(path: path, git: info, isApproved: isApproved)
                {
                    let candidate = WorkspaceCandidate(
                        path: path, name: (path as NSString).lastPathComponent, hasGit: info.hasGit,
                        branch: info.branch, remote: info.remote, isPreviouslyApproved: isApproved,
                        requiresWriteConfirmation: !isApproved && !isAuthorizedRoot(path), score: score)
                    scored.append((candidate, Self.modificationDate(path) ?? .distantPast))
                }
                // A repository is one project: its subfolders are never separate candidates.
                guard depth < Self.maxScanDepth, !info.hasGit else { continue }
                queue += Self.childDirectories(of: path).map { ($0, depth + 1) }
            }
        }
        return
            scored
            .sorted { ($0.candidate.score, $0.modified) > ($1.candidate.score, $1.modified) }
            .prefix(Self.maxCandidates)
            .map(\.candidate)
    }

    // MARK: - List

    public func list(path: String?, candidatePath: String?, maxEntries: Int?) throws -> WorkspaceListResult {
        let root = try readRoot(candidatePath: candidatePath)
        let raw = path.flatMap(Self.nonEmpty) ?? "."
        let components = try relativeComponents(raw, root: root, forWrite: false)
        let directory = try Self.openSubdirectory(components, in: openRoot(root), create: false, raw: raw)
        let limit = min(max(maxEntries ?? 200, 1), 1000)
        let names = try Self.entryNames(of: directory)
            .filter { $0 != ".git" && $0 != ".DS_Store" && !Self.secretNames.contains($0) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let entries = names.prefix(limit).map { name -> WorkspaceListEntry in
            var info = stat()
            let type = fstatat(directory.fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 ? info.st_mode & S_IFMT : 0
            return WorkspaceListEntry(
                name: name, relativePath: (components + [name]).joined(separator: "/"), isDirectory: type == S_IFDIR,
                isSymlink: type == S_IFLNK, size: type == S_IFREG ? Int64(info.st_size) : nil)
        }
        return WorkspaceListResult(
            root: root, path: components.isEmpty ? "." : components.joined(separator: "/"), entries: entries,
            truncated: names.count > limit)
    }

    // MARK: - Read

    public func read(path: String, candidatePath: String?, startLine: Int?, endLine: Int?) throws -> WorkspaceReadResult
    {
        let root = try readRoot(candidatePath: candidatePath)
        let components = try relativeComponents(path, root: root, forWrite: false)
        guard let name = components.last else {
            throw WorkspaceError.invalidArguments("\(path) is a folder; use workspace_list.")
        }
        let parent = try Self.openSubdirectory(components.dropLast(), in: openRoot(root), create: false, raw: path)
        guard let (file, info) = try Self.openRegularFile(name, in: parent, raw: path) else {
            throw WorkspaceError.notFound(path)
        }
        let bytes = try Self.readPrefix(file, limit: Self.maxReadBytes + 1, raw: path)
        let fingerprint = FileFingerprint(info, bytes: bytes)
        let absolute = root + "/" + components.joined(separator: "/")
        fileSnapshots[absolute] = fingerprint
        var content = String(decoding: bytes.prefix(Self.maxReadBytes), as: UTF8.self)
        let lines = content.split(separator: "\n", omittingEmptySubsequences: false)
        if startLine != nil || endLine != nil {
            let first = max(1, startLine ?? 1) - 1
            let last = min(endLine ?? lines.count, lines.count)
            content = first < last ? lines[first..<last].joined(separator: "\n") : ""
        }
        return WorkspaceReadResult(
            path: absolute, relativePath: components.joined(separator: "/"), content: content,
            sha256: fingerprint.sha256, lineCount: lines.count, truncated: fingerprint.truncated)
    }

    // MARK: - Write

    public func write(
        path: String, content: String?, oldText: String?, newText: String?, candidatePath: String?,
        expectedSha256: String?, context: AgentPolicyContext
    ) async throws -> WorkspaceWriteResult {
        guard content != nil || oldText != nil else {
            throw WorkspaceError.invalidArguments("Pass `content`, or `oldText` with `newText`.")
        }
        let root = try await authorizedRoot(candidatePath: candidatePath, toolName: "workspace_write", context: context)
        let components = try relativeComponents(path, root: root, forWrite: true)
        guard let name = components.last else { throw WorkspaceError.invalidArguments("Invalid file path: \(path)") }
        let absolute = root + "/" + components.joined(separator: "/")
        let parent = try Self.openSubdirectory(components.dropLast(), in: openRoot(root), create: true, raw: path)

        // Verify the file as it is now, from the one descriptor its bytes come from.
        let snapshot = fileSnapshots[absolute]
        let expected = expectedSha256.flatMap(Self.nonEmpty)?.lowercased()
        var current: (info: stat, bytes: Data)?
        if let (file, info) = try Self.openRegularFile(name, in: parent, raw: path) {
            guard snapshot != nil || expected != nil else { throw WorkspaceError.readBeforeOverwrite(path) }
            let bytes = try Self.readPrefix(file, limit: Self.maxReadBytes + 1, raw: path)
            let fingerprint = FileFingerprint(info, bytes: bytes)
            if let snapshot, snapshot != fingerprint { throw WorkspaceError.conflict }
            if let expected, expected != fingerprint.sha256 { throw WorkspaceError.conflict }
            current = (info, bytes)
        } else if snapshot != nil || expected != nil {
            throw WorkspaceError.deletedSinceRead
        }

        let data: Data
        if let oldText {
            guard let current else { throw WorkspaceError.notFound(path) }
            guard current.bytes.count <= Self.maxReadBytes else {
                throw WorkspaceError.invalidArguments("\(path) is over 512 KB; replace it with `content` instead.")
            }
            guard let existing = String(data: current.bytes, encoding: .utf8) else {
                throw WorkspaceError.invalidArguments("\(path) isn't UTF-8 text; replace it with `content` instead.")
            }
            guard !oldText.isEmpty, let first = existing.range(of: oldText) else {
                throw WorkspaceError.oldTextNotFound
            }
            var count = 1
            var searchStart = first.upperBound
            while let next = existing.range(of: oldText, range: searchStart..<existing.endIndex) {
                count += 1
                searchStart = next.upperBound
            }
            guard count == 1 else { throw WorkspaceError.oldTextAmbiguous(count) }
            data = Data(existing.replacingCharacters(in: first, with: newText ?? "").utf8)
        } else {
            data = Data((content ?? "").utf8)
        }

        let written = try Self.replaceAtomically(name, in: parent, with: data, replacing: current?.info, raw: path)
        let fingerprint = FileFingerprint(written, bytes: data.prefix(Self.maxReadBytes + 1))
        fileSnapshots[absolute] = fingerprint
        return WorkspaceWriteResult(
            path: absolute, relativePath: components.joined(separator: "/"), sha256: fingerprint.sha256,
            bytes: data.count, created: current == nil)
    }

    // MARK: - Run

    public func run(
        command: String, candidatePath: String?, timeoutSeconds: Double?, context: AgentPolicyContext
    ) async throws -> WorkspaceRunResult {
        guard !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw WorkspaceError.invalidArguments("Missing 'command'")
        }
        let root = try await authorizedRoot(candidatePath: candidatePath, toolName: "workspace_run", context: context)
        _ = try openRoot(root)
        let timeout = min(max(timeoutSeconds ?? Self.defaultRunTimeout, 1), Self.maxRunTimeout)
        return try await Self.runSandboxed(
            command, in: root, home: homePath, timeout: timeout, outputCap: Self.maxRunOutputBytes)
    }

    // MARK: - Authorization

    /// The folder this write or command may touch. Skips the question only for this thread's authorized folder or
    /// one the user already approved on this Mac; otherwise asks once and binds the answer.
    private func authorizedRoot(candidatePath: String?, toolName: String, context: AgentPolicyContext) async throws
        -> String
    {
        let candidate = try candidatePath.flatMap(Self.nonEmpty).map { try candidateDirectory($0) }
        if let bound = boundWorkspaceURL?.path, isWriteAuthorized, candidate == nil || candidate == bound {
            return bound
        }
        if let candidate, approvalStore.isApproved(candidate) {
            try bind(candidate)
            await context.onWorkspaceBound?(WorkspaceBindingEvent(path: candidate, created: false))
            return candidate
        }
        let root = try await requestFolder(
            known: candidate ?? boundWorkspaceURL?.path, toolName: toolName, context: context)
        await context.onWorkspaceBound?(WorkspaceBindingEvent(path: root, created: false))
        return root
    }

    /// Asks the user to confirm `known` (or choose a folder when nil), then binds and approves the answer. A
    /// cancelled turn binds nothing, whatever the answer.
    private func requestFolder(known: String?, toolName: String, context: AgentPolicyContext) async throws -> String {
        let root = try await askForFolder(
            known: known, toolName: toolName,
            summary: known.map { "Make these changes in \(abbreviateHome($0))?" }
                ?? "Choose a folder for these changes",
            context: context)
        try bind(root)
        approvalStore.approve(root)
        return root
    }

    private func askForFolder(known: String?, toolName: String, summary: String, context: AgentPolicyContext)
        async throws -> String
    {
        let request = WorkspaceApprovalRequest(
            kind: known == nil ? .chooseFolder : .confirmCandidate,
            candidatePath: known,
            actionSummary: summary,
            toolName: toolName)
        guard let handler = context.workspaceApprovalHandler else { throw WorkspaceError.writeCancelled }
        let decision = await handler(request)
        guard !Task.isCancelled else { throw WorkspaceError.cancelled }
        guard decision.allowed, let chosen = decision.chosenWorkspacePath.flatMap(Self.nonEmpty) ?? known else {
            throw WorkspaceError.writeCancelled
        }
        return try candidateDirectory(chosen)
    }

    private func bind(_ canonicalPath: String) throws {
        let directory = try Self.openDirectory(canonicalPath)
        boundWorkspaceIdentity = FileIdentity(try directory.status())
        boundWorkspaceURL = URL(fileURLWithPath: canonicalPath, isDirectory: true)
        isWriteAuthorized = true
        unresolvedExistingLookup = false
    }

    private func clearBinding() {
        boundWorkspaceURL = nil
        boundWorkspaceIdentity = nil
        isWriteAuthorized = false
    }

    private func isAuthorizedRoot(_ path: String) -> Bool {
        isWriteAuthorized && boundWorkspaceURL?.path == path
    }

    /// Reads go to the bound folder, a previously approved folder on this Mac, or a candidate
    /// surfaced by `workspace_locate` in this session (never an arbitrary unlocated path).
    private func readRoot(candidatePath: String?) throws -> String {
        if let candidate = candidatePath.flatMap(Self.nonEmpty) {
            let canonical = try candidateDirectory(candidate)
            let isAllowed =
                canonical == boundWorkspaceURL?.path
                || approvalStore.isApproved(canonical)
                || locatedCandidatePaths.contains(canonical)
            guard isAllowed else { throw WorkspaceError.sensitiveLocation(candidate) }
            return canonical
        }
        guard let bound = boundWorkspaceURL?.path else { throw WorkspaceError.noWorkspace }
        return bound
    }

    /// The canonical form of an existing folder that passes `validateAllowedPath`.
    private func candidateDirectory(_ raw: String) throws -> String {
        guard !raw.contains("\0"), let canonical = Self.canonicalPath(expandingTilde(raw)), Self.isDirectory(canonical)
        else {
            throw WorkspaceError.notADirectory(raw)
        }
        try validateAllowedPath(canonicalPath: canonical, raw: raw)
        return canonical
    }

    /// The one policy for which folders may be a project: never the filesystem root, the home folder or a folder
    /// that contains it, a shared top-level folder, a system folder, anything in `~/Library`, or a path with a
    /// hidden component such as `~/.ssh`. Temporary folders (`/tmp/…`, `/var/folders/…`) qualify.
    private static func isAllowedWorkspacePath(_ canonical: String, home: String) -> Bool {
        let segments = canonical.split(separator: "/").map(String.init)
        let isHidden = segments.contains { $0.hasPrefix(".") }
        let isSystem = systemRoots.contains { isInside(canonical, root: $0) }
        let isOhmRuntimeTemp =
            (isInside(canonical, root: "/tmp") || isInside(canonical, root: "/private/tmp")
                || isInside(canonical, root: "/var/folders") || isInside(canonical, root: "/private/var/folders"))
            && segments.contains { seg in
                let lower = seg.lowercased()
                return lower.hasPrefix("ohm-claude-mcp-") || lower.hasPrefix("ohm-codex-")
                    || lower.hasPrefix("ohm-run-") || (lower.hasPrefix("o-") && lower.count >= 35)
            }
        return canonical.hasPrefix("/") && canonical != "/" && !isHidden && !isSystem && !isOhmRuntimeTemp
            && !sharedRoots.contains(canonical) && !isInside(home, root: canonical)
            && !isInside(canonical, root: home + "/Library")
    }

    /// Canonicalizes and validates an existing project folder path against Ohm's workspace safety
    /// policy (no system roots, hidden directories, home directory, or `~/Library`).
    public static func validatedWorkspaceDirectory(
        _ raw: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String? {
        guard !raw.contains("\0") else { return nil }
        let expanded = (raw as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { return nil }
        let canonical = URL(fileURLWithPath: expanded).resolvingSymlinksInPath().standardizedFileURL.path
        let home = URL(fileURLWithPath: homeDirectory.path).resolvingSymlinksInPath().standardizedFileURL.path
        guard isAllowedWorkspacePath(canonical, home: home) else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: canonical, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }
        return canonical
    }

    func validateAllowedPath(canonicalPath path: String, raw: String) throws {
        guard Self.isAllowedWorkspacePath(path, home: homePath) else {
            throw WorkspaceError.sensitiveLocation(raw)
        }
    }

    // MARK: - Path Confinement

    /// `raw` as the components below `root`. `.` and empty segments drop out; `..`, NUL, absolute paths outside
    /// `root`, and credential folders are refused, as is anything in `.git` (case-insensitively) when writing.
    /// Unapproved reads also refuse `.env*` and private key files.
    private func relativeComponents(_ raw: String, root: String, forWrite: Bool) throws -> [String] {
        let trimmed = expandingTilde(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !trimmed.contains("\0") else { throw WorkspaceError.invalidArguments("Invalid path: \(raw)") }
        var relative = Substring(trimmed)
        if trimmed.hasPrefix("/") {
            // The root has no links in it, and the agent may name a file by a path that does.
            let file = URL(filePath: trimmed)
            let path =
                Self.isInside(trimmed, root: root)
                ? trimmed
                : Self.canonicalPath(file.deletingLastPathComponent().path).map { $0 + "/" + file.lastPathComponent }
            guard let path, Self.isInside(path, root: root) else { throw WorkspaceError.outsideWorkspace(raw) }
            relative = path.dropFirst(root.count)
        }
        let components = relative.split(separator: "/").map(String.init).filter { $0 != "." }
        guard !components.contains("..") else { throw WorkspaceError.outsideWorkspace(raw) }
        let lowered = components.map { $0.lowercased() }
        if lowered.contains(where: { Self.secretNames.contains($0) }) || (forWrite && lowered.contains(".git")) {
            throw WorkspaceError.sensitiveLocation(raw)
        }
        if !forWrite, !isAuthorizedRoot(root), let last = lowered.last, Self.isSensitiveSecretFile(last) {
            throw WorkspaceError.sensitiveLocation(raw)
        }
        return components
    }

    /// Whether `path` is a credential file or in a credential folder.
    static func holdsSecrets(_ path: String) -> Bool {
        let names = path.lowercased().split(separator: "/").map(String.init)
        return !secretNames.isDisjoint(with: names) || names.last.map(isSensitiveSecretFile) == true
    }

    private static func isSensitiveSecretFile(_ loweredName: String) -> Bool {
        loweredName == ".env" || loweredName.hasPrefix(".env.") || loweredName == "id_rsa"
            || loweredName == "id_ed25519" || loweredName == "id_ecdsa" || loweredName.hasSuffix(".pem")
            || loweredName.hasSuffix(".key") || loweredName.hasSuffix(".p12")
    }

    /// Opens `root`, refusing a symlink anywhere in its path; the bound folder must still be the one bound.
    private func openRoot(_ root: String) throws -> OpenDescriptor {
        let isBound = root == boundWorkspaceURL?.path
        guard let directory = try? Self.openDirectory(root) else {
            if isBound { clearBinding() }
            throw WorkspaceError.workspaceReplaced(root)
        }
        if isBound, let pinned = boundWorkspaceIdentity, pinned != FileIdentity(try directory.status()) {
            clearBinding()
            throw WorkspaceError.workspaceReplaced(root)
        }
        return directory
    }

    private func expandingTilde(_ path: String) -> String {
        if path == "~" { return homeDirectory.path }
        if path.hasPrefix("~/") { return homeDirectory.path + String(path.dropFirst(1)) }
        return path
    }

    private func abbreviateHome(_ path: String) -> String {
        let home = Self.canonicalPath(homeDirectory.path) ?? homeDirectory.path
        guard Self.isInside(path, root: home) else { return path }
        return "~" + path.dropFirst(home.count)
    }

    // MARK: - Descriptors

    /// An open file descriptor, closed when the last reference goes away.
    final class OpenDescriptor {
        let fd: Int32

        init(_ fd: Int32) {
            self.fd = fd
        }

        deinit { close(fd) }

        func status() throws -> stat {
            var info = stat()
            guard fstat(fd, &info) == 0 else { throw WorkspaceError.io("Could not stat: \(errorText())") }
            return info
        }
    }

    /// Opens a canonical folder path, refusing a symlink in any component, the last included (`O_NOFOLLOW_ANY`;
    /// the kernel rejects it combined with `O_NOFOLLOW`).
    static func openDirectory(_ canonicalPath: String) throws -> OpenDescriptor {
        let fd = open(canonicalPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw WorkspaceError.notADirectory(canonicalPath) }
        return OpenDescriptor(fd)
    }

    /// Opens the folder `components` names below `directory`, one no-follow `openat` per step; `create` makes
    /// missing ones with `mkdirat`.
    static func openSubdirectory(
        _ components: some Sequence<String>, in directory: OpenDescriptor, create: Bool, raw: String
    ) throws -> OpenDescriptor {
        var current = directory
        for component in components {
            let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
            var fd = openat(current.fd, component, flags)
            if fd < 0, errno == ENOENT, create {
                guard mkdirat(current.fd, component, 0o755) == 0 || errno == EEXIST else {
                    throw WorkspaceError.io("Could not create a folder for \(raw): \(errorText())")
                }
                fd = openat(current.fd, component, flags)
            }
            guard fd >= 0 else { throw openFailure(errno, name: component, in: current, raw: raw) }
            current = OpenDescriptor(fd)
        }
        return current
    }

    /// Opens regular file `name` in `directory` without following a symlink or blocking on a FIFO; nil when it
    /// doesn't exist. Folders, FIFOs, sockets, and devices are refused.
    static func openRegularFile(_ name: String, in directory: OpenDescriptor, raw: String) throws
        -> (OpenDescriptor, stat)?
    {
        let fd = openat(directory.fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            let code = errno
            if code == ENOENT { return nil }
            throw openFailure(code, name: name, in: directory, raw: raw)
        }
        let file = OpenDescriptor(fd)
        let info = try file.status()
        switch info.st_mode & S_IFMT {
        case S_IFREG: return (file, info)
        case S_IFDIR: throw WorkspaceError.invalidArguments("\(raw) is a folder; use workspace_list.")
        default: throw WorkspaceError.invalidArguments("\(raw) is not a regular file.")
        }
    }

    private static func openFailure(_ code: Int32, name: String, in directory: OpenDescriptor, raw: String)
        -> WorkspaceError
    {
        var info = stat()
        if code == ELOOP
            || (fstatat(directory.fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0
                && info.st_mode & S_IFMT == S_IFLNK)
        {
            return .symlinkRefused(raw)
        }
        switch code {
        case ENOENT: return .notFound(raw)
        case ENOTDIR: return .notADirectory(raw)
        default: return .io("Could not open \(raw): \(String(cString: strerror(code)))")
        }
    }

    /// Reads at most `limit` bytes from the descriptor's current offset.
    static func readPrefix(_ file: OpenDescriptor, limit: Int, raw: String) throws -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while data.count < limit {
            let count = Darwin.read(file.fd, &buffer, min(buffer.count, limit - data.count))
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw WorkspaceError.io("Could not read \(raw): \(errorText())") }
            if count == 0 { break }
            data.append(contentsOf: buffer[0..<count])
        }
        return data
    }

    /// Entry names in an open folder, read through a duplicate descriptor so the folder's own stays usable.
    static func entryNames(of directory: OpenDescriptor) throws -> [String] {
        let copy = dup(directory.fd)
        guard copy >= 0, let stream = fdopendir(copy) else {
            if copy >= 0 { close(copy) }
            throw WorkspaceError.io("Could not list the folder: \(errorText())")
        }
        defer { closedir(stream) }
        rewinddir(stream)
        var names: [String] = []
        while let entry = readdir(stream) {
            let length = Int(entry.pointee.d_namlen)
            let name = withUnsafeBytes(of: entry.pointee.d_name) { String(decoding: $0.prefix(length), as: UTF8.self) }
            if name != ".", name != ".." { names.append(name) }
        }
        return names
    }

    /// Writes `data` to a new temp file beside `name`, syncs it, re-checks that `name` is still the file that was
    /// verified (`original`) or still absent, then renames it into place. Returns the written file's status.
    static func replaceAtomically(
        _ name: String, in directory: OpenDescriptor, with data: Data, replacing original: stat?, raw: String
    ) throws -> stat {
        let temporary = ".ohm-write-\(UUID().uuidString).tmp"
        let fd = openat(directory.fd, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard fd >= 0 else { throw WorkspaceError.io("Could not write \(raw): \(errorText())") }
        var committed = false
        defer { if !committed { unlinkat(directory.fd, temporary, 0) } }
        let written: stat
        do {
            let file = OpenDescriptor(fd)
            // A rewritten script stays executable.
            if let original { fchmod(fd, original.st_mode & 0o7777) }
            guard PrivateFile.writeAll(data, to: file.fd) else {
                throw WorkspaceError.io("Could not write \(raw): \(errorText())")
            }
            guard fsync(fd) == 0 else { throw WorkspaceError.io("Could not write \(raw): \(errorText())") }
            written = try file.status()
        }
        var now = stat()
        let present = fstatat(directory.fd, name, &now, AT_SYMLINK_NOFOLLOW) == 0
        if let original {
            guard present, FileFingerprint.Version(now) == FileFingerprint.Version(original) else {
                throw WorkspaceError.conflict
            }
            guard renameat(directory.fd, temporary, directory.fd, name) == 0 else {
                throw WorkspaceError.io("Could not write \(raw): \(errorText())")
            }
        } else {
            guard !present else { throw WorkspaceError.conflict }
            guard renameatx_np(directory.fd, temporary, directory.fd, name, UInt32(RENAME_EXCL)) == 0 else {
                throw errno == EEXIST
                    ? WorkspaceError.conflict : WorkspaceError.io("Could not write \(raw): \(errorText())")
            }
        }
        committed = true
        return written
    }

    static func errorText() -> String { String(cString: strerror(errno)) }

    // MARK: - Filesystem

    static func canonicalPath(_ path: String) -> String? {
        guard !path.isEmpty, let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    static func isInside(_ path: String, root: String) -> Bool {
        path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    static func isDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    static func nonEmpty(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func sanitizedFolderName(_ raw: String) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let forbidden = CharacterSet(charactersIn: "/\\:").union(.controlCharacters)
        guard !name.isEmpty, name != ".", name != "..", !name.hasPrefix("."), name.count <= 128,
            name.rangeOfCharacter(from: forbidden) == nil
        else {
            throw WorkspaceError.invalidName(raw)
        }
        return name
    }

    static func modificationDate(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    /// Visible, non-symlinked subfolders, skipping dependency and build output folders.
    static func childDirectories(of path: String) -> [String] {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        let children =
            (try? FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        return children.compactMap { child in
            let values = try? child.resourceValues(forKeys: Set(keys))
            guard values?.isDirectory == true, values?.isSymbolicLink != true,
                !skippedDirectoryNames.contains(child.lastPathComponent)
            else { return nil }
            return path + "/" + child.lastPathComponent
        }
    }

    /// The components of a `filename` probe: a relative path inside a candidate, never `..`, absolute, or NUL.
    static func probeComponents(_ filename: String) throws -> [String] {
        let components = filename.split(separator: "/").map(String.init).filter { $0 != "." }
        guard !filename.hasPrefix("/"), !filename.hasPrefix("~"), !filename.contains("\0"), !components.isEmpty,
            !components.contains("..")
        else {
            throw WorkspaceError.invalidArguments("filename must be a relative path inside the project: \(filename)")
        }
        return components
    }

    /// Whether `components` names an entry inside `folder` that is reached and is itself not a symlink.
    static func containsEntry(_ components: [String], in folder: String) -> Bool {
        guard let name = components.last, let root = try? openDirectory(folder),
            let parent = try? openSubdirectory(components.dropLast(), in: root, create: false, raw: name)
        else { return false }
        var info = stat()
        return fstatat(parent.fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 && info.st_mode & S_IFMT != S_IFLNK
    }

    // MARK: - Git

    struct GitInfo {
        var hasGit = false
        var branch: String?
        var remote: String?
    }

    /// Reads `.git/HEAD` and `.git/config` through no-follow descriptors inside the candidate; never spawns git.
    /// A symlinked `.git`, `HEAD`, or `config` counts as absent. A worktree's or submodule's `.git` file is
    /// followed only to `<project>/.git/worktrees/…` or `<project>/.git/modules/…` of an allowed project.
    func gitInfo(at path: String) -> GitInfo {
        guard let candidate = try? Self.openDirectory(path) else { return GitInfo() }
        let fd = openat(candidate.fd, ".git", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return GitInfo() }
        let dotGit = Self.OpenDescriptor(fd)
        guard let info = try? dotGit.status() else { return GitInfo() }
        let gitDirectory: OpenDescriptor
        let commonDirectory: OpenDescriptor
        switch info.st_mode & S_IFMT {
        case S_IFDIR:
            gitDirectory = dotGit
            commonDirectory = dotGit
        case S_IFREG:
            guard let pointer = try? Self.readPrefix(dotGit, limit: 4096, raw: ".git"),
                let linked = linkedGitDirectories(String(decoding: pointer, as: UTF8.self), from: path),
                let git = try? Self.openDirectory(linked.gitDir), let common = try? Self.openDirectory(linked.commonDir)
            else { return GitInfo() }
            gitDirectory = git
            commonDirectory = common
        default:
            return GitInfo()
        }
        let head = Self.readSmallFile("HEAD", in: gitDirectory)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let branch = head.flatMap {
            $0.hasPrefix("ref: refs/heads/") ? String($0.dropFirst("ref: refs/heads/".count)) : nil
        }
        let config = Self.readSmallFile("config", in: commonDirectory) ?? ""
        return GitInfo(hasGit: true, branch: branch, remote: Self.originURL(inGitConfig: config))
    }

    /// The git and common directories a `gitdir:` pointer names, when it is a linked worktree or submodule of an
    /// allowed project.
    private func linkedGitDirectories(_ pointer: String, from path: String) -> (gitDir: String, commonDir: String)? {
        guard let line = pointer.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") }) else { return nil }
        let target = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        guard let gitDir = Self.canonicalPath(target.hasPrefix("/") ? target : path + "/" + target),
            let marker = gitDir.range(of: "/.git/")
        else { return nil }
        let project = String(gitDir[..<marker.lowerBound])
        let rest = gitDir[marker.upperBound...]
        guard (try? validateAllowedPath(canonicalPath: project, raw: project)) != nil else { return nil }
        if rest.hasPrefix("worktrees/") { return (gitDir, project + "/.git") }
        if rest.hasPrefix("modules/") { return (gitDir, gitDir) }
        return nil
    }

    private static func readSmallFile(_ name: String, in directory: OpenDescriptor) -> String? {
        guard let (file, _) = try? openRegularFile(name, in: directory, raw: name),
            let data = try? readPrefix(file, limit: 64 * 1024, raw: name)
        else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// The `origin` remote's url, else the first remote url in a git config, with credentials and tokens stripped.
    static func originURL(inGitConfig config: String) -> String? {
        var section = ""
        var first: String?
        for rawLine in config.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                section = line
                continue
            }
            guard section.hasPrefix("[remote "), line.hasPrefix("url") else { continue }
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == "url" else { continue }
            let url = sanitizeRemoteURL(parts[1].trimmingCharacters(in: .whitespaces))
            if section == #"[remote "origin"]"# { return url }
            first = first ?? url
        }
        return first
    }

    /// Removes embedded userinfo (`user:pass@`, `token@`), query parameters, and fragments from a Git remote URL.
    static func sanitizeRemoteURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }

        if trimmed.contains("://"),
            var components = URLComponents(string: trimmed),
            let scheme = components.scheme?.lowercased(),
            ["http", "https", "ssh", "git", "git+http", "git+https", "git+ssh"].contains(scheme)
        {
            components.user = nil
            components.password = nil
            components.query = nil
            components.fragment = nil
            if let sanitized = components.string {
                return sanitized
            }
        }

        // Handle non-standard URL syntax (such as unescaped '@' in passwords) and SCP-style remotes.
        var working = trimmed
        if let queryStart = working.firstIndex(of: "?") {
            working = String(working[..<queryStart])
        }
        if let fragmentStart = working.firstIndex(of: "#") {
            working = String(working[..<fragmentStart])
        }
        if let schemeRange = working.range(of: "://") {
            let prefix = String(working[..<schemeRange.upperBound])
            let remainder = String(working[schemeRange.upperBound...])
            let authorityEnd = remainder.firstIndex(of: "/") ?? remainder.endIndex
            let authority = remainder[..<authorityEnd]
            let path = remainder[authorityEnd...]
            if let lastAt = authority.lastIndex(of: "@") {
                return prefix + String(authority[authority.index(after: lastAt)...]) + String(path)
            }
            return prefix + remainder
        }
        let firstSlash = working.firstIndex(of: "/") ?? working.endIndex
        let beforeSlash = working[..<firstSlash]
        if let lastAt = beforeSlash.lastIndex(of: "@") {
            let userinfo = working[..<lastAt]
            let afterAt = working[working.index(after: lastAt)...]
            let afterAtSlash = afterAt.firstIndex(of: "/") ?? afterAt.endIndex
            let afterAtColon = afterAt.firstIndex(of: ":")
            // Preserve the standard public `git@host:org/repo.git` SCP syntax while stripping
            // tokens, passwords, or non-standard usernames embedded before `@`.
            if userinfo.lowercased() == "git", let afterAtColon, afterAtColon < afterAtSlash {
                return working
            }
            return String(afterAt)
        }
        return working
    }

    /// `git@github.com:Owner/Repo.git`, `https://github.com/owner/repo` → `github.com/owner/repo`.
    static func normalizedRemote(_ remote: String) -> String {
        var value = remote.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if let scheme = value.range(of: "://") { value = String(value[scheme.upperBound...]) }
        if let at = value.firstIndex(of: "@"), !value[..<at].contains("/") {
            value = String(value[value.index(after: at)...])
        }
        if let colon = value.firstIndex(of: ":"), !value[..<colon].contains("/") {
            value.replaceSubrange(colon...colon, with: "/")
        }
        while value.hasSuffix("/") { value.removeLast() }
        if value.hasSuffix(".git") { value.removeLast(4) }
        return value
    }

    // MARK: - Ranking

    struct CandidateMatcher {
        let query: String?
        let gitRemote: String?
        let branch: String?
        /// A validated relative path from `probeComponents`.
        let filename: [String]?

        var hasCriteria: Bool { query != nil || gitRemote != nil || branch != nil || filename != nil }

        /// The candidate's score, or nil when the folder isn't a candidate. With criteria, at least one must match;
        /// without, every repository and approved folder is a candidate.
        func score(path: String, git: GitInfo, isApproved: Bool) -> Int? {
            var score = 0
            if let gitRemote, let remote = git.remote {
                let wanted = OhmWorkspaceService.normalizedRemote(gitRemote)
                let actual = OhmWorkspaceService.normalizedRemote(remote)
                if actual == wanted { score += 100 } else if actual.contains(wanted) { score += 60 }
            }
            if let branch, git.branch == branch { score += 30 }
            if let filename, OhmWorkspaceService.containsEntry(filename, in: path) { score += 40 }
            if let query = query?.lowercased() {
                let name = (path as NSString).lastPathComponent.lowercased()
                if name == query {
                    score += 50
                } else if name.contains(query) {
                    score += 30
                } else if path.lowercased().contains(query) {
                    score += 15
                }
            }
            if hasCriteria {
                guard score > 0 else { return nil }
            } else if !git.hasGit && !isApproved {
                return nil
            }
            return score + (isApproved ? 20 : 0)
        }
    }

    // MARK: - Sandboxed Shell

    /// Runs `/bin/sh -c command` under `sandbox-exec` with `seatbeltProfile`: it reads system and toolchain folders
    /// and reads and writes only `directory` and a private per-run temp folder, with a minimal environment that
    /// inherits nothing from Ohm. It runs in its own process group with bounded output; the group is stopped when the
    /// command exits, times out, or the calling task is cancelled, so nothing it started outlives the call.
    static func runSandboxed(
        _ command: String, in directory: String, home: String, timeout: Double, outputCap: Int,
        sandboxExecutable: String = sandboxExecutable
    ) async throws -> WorkspaceRunResult {
        guard access(sandboxExecutable, X_OK) == 0 else { throw WorkspaceError.sandboxUnavailable }
        let scratchURL = try SubprocessLifecycle.makePrivateTempDir(prefix: "ohm-run")
        defer { SubprocessLifecycle.removePrivateTempDir(scratchURL) }
        let scratch = canonicalPath(scratchURL.path) ?? scratchURL.path
        let profile = try seatbeltProfile(workspace: directory, temporary: scratch, home: home)
        guard !Task.isCancelled else { throw WorkspaceError.cancelled }
        let spawned = SubprocessLifecycle.spawnChild(
            arguments: [sandboxExecutable, "-p", profile, "/bin/sh", "-c", command],
            environment: sandboxEnvironment(workspace: directory, temporary: scratch),
            workingDirectory: URL(fileURLWithPath: directory, isDirectory: true),
            separateStderr: true)
        guard case .success(let child) = spawned, let stderrFD = child.stderr else {
            throw WorkspaceError.io("Could not start the command")
        }
        let reaped = ReapFlag()
        let result = await withTaskCancellationHandler {
            await waitForExit(
                child, stderrFD: stderrFD, timeout: timeout, outputCap: outputCap, reaped: reaped,
                directory: directory)
        } onCancel: {
            reaped.state.withLock { isReaped in
                if !isReaped { _ = kill(-child.pid, SIGKILL) }
            }
        }
        guard !Task.isCancelled else { throw WorkspaceError.cancelled }
        return result
    }

    /// Set once the child is reaped, so a late cancellation never signals a recycled process group.
    final class ReapFlag: Sendable {
        let state = Mutex(false)
    }

    private static let waitQueue = DispatchQueue(
        label: "app.ohm.workspace.wait", qos: .userInitiated, attributes: .concurrent)

    private static func waitForExit(
        _ child: SubprocessLifecycle.SpawnedChild, stderrFD: Int32, timeout: Double, outputCap: Int,
        reaped: ReapFlag, directory: String
    ) async -> WorkspaceRunResult {
        await withCheckedContinuation { continuation in
            let readers = DispatchGroup()
            let stdout = CappedOutput(fd: child.stdout, cap: outputCap, group: readers)
            let stderr = CappedOutput(fd: stderrFD, cap: outputCap, group: readers)
            let settled = Mutex(false)
            let queue = waitQueue
            let source = DispatchSource.makeProcessSource(identifier: child.pid, eventMask: .exit, queue: queue)
            let timer = DispatchSource.makeTimerSource(queue: queue)

            func finish(timedOut: Bool) {
                guard
                    settled.withLock({
                        if $0 { return false }
                        $0 = true
                        return true
                    })
                else { return }
                source.cancel()
                timer.cancel()
                var status: Int32 = 0
                var exited = false
                if !timedOut {
                    var waited: pid_t
                    repeat {
                        waited = reaped.state.withLock { isReaped in
                            let r = waitpid(child.pid, &status, 0)
                            if r == child.pid { isReaped = true }
                            return r
                        }
                    } while waited < 0 && errno == EINTR
                    exited = waited == child.pid
                }
                reaped.state.withLock { $0 = true }
                SubprocessLifecycle.terminateProcessGroup(pid: child.pid)
                SubprocessLifecycle.unregisterTrackedPID(child.pid)
                stdout.stopReading()
                stderr.stopReading()
                _ = readers.wait(timeout: .now() + 2)
                let signal = status & 0x7f
                let exitCode: Int32 = !exited ? -1 : signal == 0 ? (status >> 8) & 0xff : 128 + signal
                continuation.resume(
                    returning: WorkspaceRunResult(
                        exitCode: exitCode, stdout: stdout.text, stderr: stderr.text, timedOut: timedOut && !exited,
                        outputTruncated: stdout.truncated || stderr.truncated, workingDirectory: directory))
            }

            source.setEventHandler { finish(timedOut: false) }
            timer.schedule(deadline: .now() + timeout)
            timer.setEventHandler { finish(timedOut: true) }
            source.resume()
            timer.resume()
            // Handle a child that already exited before the process source was armed.
            var probeStatus: Int32 = 0
            if waitpid(child.pid, &probeStatus, WNOHANG | WNOWAIT) == child.pid {
                finish(timedOut: false)
            }
        }
    }

    /// The whole environment a sandboxed command sees: nothing from Ohm's own, so no tokens or keys leak in.
    static func sandboxEnvironment(workspace: String, temporary: String) -> [String: String] {
        [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
            "HOME": workspace, "TMPDIR": temporary + "/", "LANG": "en_US.UTF-8", "TERM": "dumb",
        ]
    }

    /// A deny-by-default Seatbelt profile, so everything outside the rules below (the rest of the home folder
    /// included) stays closed. Later rules win: system and toolchain folders are readable; the workspace and the
    /// run's temp folder are open for reading and writing; and credential folders and `~/Library` are closed even to
    /// metadata. (A broad deny on the home folder would also break `getcwd` for a workspace inside it.)
    static func seatbeltProfile(workspace: String, temporary: String, home: String) throws -> String {
        let readable = [
            "(literal \"/\")", "(subpath \"/usr\")", "(subpath \"/bin\")", "(subpath \"/sbin\")",
            "(subpath \"/System\")", "(subpath \"/Library/Developer\")", "(subpath \"/Library/Apple\")",
            "(literal \"/Library/Preferences/com.apple.dt.Xcode.plist\")",
            #"(regex #"^/Applications/Xcode[^/]*\.app/")"#,
            "(subpath \"/opt/homebrew\")", "(subpath \"/usr/local\")", "(literal \"/dev/null\")",
            "(literal \"/dev/urandom\")", "(literal \"/dev/random\")", "(literal \"/dev/zero\")",
            "(subpath \"/dev/fd\")",
            "(subpath \"/private/var/db\")", "(subpath \"/private/etc\")", "(literal \"/private/var/select/sh\")",
        ]
        let secrets = try
            (secretNames.sorted() + ["Library", ".config", ".gitconfig", ".git-credentials", ".zsh_history"])
            .map { "(subpath \(try seatbeltString(home + "/" + $0)))" }
        return """
            (version 1)
            (deny default)
            (allow process-exec process-fork)
            (allow signal (target same-sandbox))
            (allow sysctl-read)
            (allow mach-lookup (global-name "com.apple.system.opendirectoryd.libinfo") \
            (global-name "com.apple.system.notification_center") (global-name "com.apple.system.logger"))
            (allow ipc-posix-shm-read-data (ipc-posix-name "apple.shm.notification_center"))
            (allow file-read-metadata)
            (allow file-read* \(readable.joined(separator: " ")))
            (allow file-write-data (literal "/dev/null") (literal "/dev/zero") (subpath "/dev/fd"))
            (allow file-ioctl (literal "/dev/null") (subpath "/dev/fd"))
            (allow file-read* file-write* (subpath \(try seatbeltString(workspace))) \
            (subpath \(try seatbeltString(temporary))))
            (deny file-write* (literal \(try seatbeltString(workspace + "/.git"))) \
            (subpath \(try seatbeltString(workspace + "/.git/hooks"))) \
            (literal \(try seatbeltString(workspace + "/.git/config"))) \
            (literal \(try seatbeltString(workspace + "/.git/commondir"))) \
            (literal \(try seatbeltString(workspace + "/.git/config.worktree"))) \
            (subpath \(try seatbeltString(workspace + "/.git/modules"))) \
            (subpath \(try seatbeltString(workspace + "/.git/worktrees"))))
            (deny file-read* file-write* \(secrets.joined(separator: " ")))
            """
    }

    /// `path` as a Seatbelt string literal; control characters are refused rather than escaped.
    static func seatbeltString(_ path: String) throws -> String {
        guard !path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            throw WorkspaceError.invalidArguments("Refusing a path with control characters: \(path.debugDescription)")
        }
        let escaped = path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    /// Drains and then closes a pipe on a background thread using non-blocking `poll()`, keeping only the
    /// first `cap` bytes and exiting promptly when `stopReading()` fires even if a detached grandchild holds
    /// the write end open.
    final class CappedOutput: Sendable {
        private let state = Mutex<(data: Data, truncated: Bool, stop: Bool)>((Data(), false, false))

        init(fd: Int32, cap: Int, group: DispatchGroup) {
            let flags = fcntl(fd, F_GETFL, 0)
            if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                var buffer = [UInt8](repeating: 0, count: 16 * 1024)
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                while true {
                    let count = Darwin.read(fd, &buffer, buffer.count)
                    if count > 0 {
                        self.state.withLock { output in
                            let room = max(cap - output.data.count, 0)
                            output.data.append(contentsOf: buffer[0..<min(count, room)])
                            if count > room { output.truncated = true }
                        }
                        continue
                    }
                    if count == 0 { break }
                    if errno == EINTR { continue }
                    if errno == EAGAIN || errno == EWOULDBLOCK {
                        if self.state.withLock({ $0.stop }) { break }
                        pfd.revents = 0
                        _ = Darwin.poll(&pfd, 1, 50)
                        continue
                    }
                    break
                }
                close(fd)
                group.leave()
            }
        }

        func stopReading() {
            state.withLock { $0.stop = true }
        }

        var text: String { state.withLock { String(decoding: $0.data, as: UTF8.self) } }
        var truncated: Bool { state.withLock { $0.truncated } }
    }
}
