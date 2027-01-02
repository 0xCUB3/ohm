import CryptoKit
import Darwin
import Foundation
import Synchronization

// MARK: - Types

public struct WorkspaceApprovalRequest: Sendable, Equatable {
    public enum Kind: String, Sendable, Equatable, Codable {
        case confirmCandidate
        case chooseFolder
    }

    public let requestID: UUID
    public let kind: Kind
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
    public let chosenWorkspacePath: String?

    public init(allowed: Bool, chosenWorkspacePath: String? = nil) {
        self.allowed = allowed
        self.chosenWorkspacePath = chosenWorkspacePath
    }
}

public struct WorkspaceBindingEvent: Sendable, Equatable {
    public let path: String
    public let created: Bool

    public init(path: String, created: Bool) {
        self.path = path
        self.created = created
    }
}

public struct FileIdentity: Sendable, Equatable, Hashable, Codable {
    public let device: Int32
    public let inode: UInt64

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
    }
}

public struct FileFingerprint: Sendable, Equatable, Codable {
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
    public let sha256: String
    public let truncated: Bool
    public let isComplete: Bool

    init(_ info: stat, bytes: Data, isComplete: Bool = true) {
        version = Version(info)
        let digest = SHA256.hash(data: bytes.prefix(OhmWorkspaceService.maxReadBytes))
        sha256 = String(unsafeUninitializedCapacity: 64) { buffer in
            var index = 0
            for byte in digest {
                let hi = byte >> 4
                let lo = byte & 0x0F
                buffer[index] = hi < 10 ? 0x30 + hi : 0x57 + hi
                buffer[index + 1] = lo < 10 ? 0x30 + lo : 0x57 + lo
                index += 2
            }
            return index
        }
        truncated = bytes.count > OhmWorkspaceService.maxReadBytes
        self.isComplete = isComplete && !truncated
    }

    public func matchesContent(of other: FileFingerprint) -> Bool {
        version == other.version && sha256 == other.sha256 && truncated == other.truncated
    }
}

public protocol WorkspaceApprovalStore: Sendable {
    func approvedPaths() -> Set<String>
    func approve(_ path: String)
    func remove(_ path: String)
}

extension WorkspaceApprovalStore {
    public func isApproved(_ canonicalPath: String) -> Bool { approvedPaths().contains(canonicalPath) }
}

public struct UserDefaultsWorkspaceApprovalStore: WorkspaceApprovalStore {
    public static let key = "ohm.workspace.approvedPaths"
    private let suiteName: String?

    public init(suiteName: String? = nil) { self.suiteName = suiteName }
    private var defaults: UserDefaults { suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    public func approvedPaths() -> Set<String> { Set(defaults.stringArray(forKey: Self.key) ?? []) }

    public func approve(_ path: String) {
        var paths = approvedPaths()
        guard paths.insert(path).inserted else { return }
        defaults.set(paths.sorted(), forKey: Self.key)
    }

    public func remove(_ path: String) {
        var paths = approvedPaths()
        guard paths.remove(path) != nil else { return }
        defaults.set(paths.sorted(), forKey: Self.key)
    }
}

public final class InMemoryWorkspaceApprovalStore: WorkspaceApprovalStore {
    private let paths: Mutex<Set<String>>

    public init(_ paths: Set<String> = []) { self.paths = Mutex(paths) }
    public func approvedPaths() -> Set<String> { paths.withLock { $0 } }
    public func approve(_ path: String) { paths.withLock { _ = $0.insert(path) } }
    public func remove(_ path: String) { paths.withLock { _ = $0.remove(path) } }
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
    case partialReadBeforeOverwrite(String)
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
        case .partialReadBeforeOverwrite(let path):
            "\(path) was only partially read with workspace_read. Edit it with oldText/newText, or read the full file with startLine/endLine (or pass expectedSha256) before overwriting it."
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
    public let boundPath: String?
    public let unresolvedExistingLookup: Bool
}

public struct WorkspaceListEntry: Sendable, Equatable, Codable {
    public let name: String
    public let relativePath: String
    public let isDirectory: Bool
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
    public let nextStartLine: Int?

    public init(
        path: String, relativePath: String, content: String, sha256: String, lineCount: Int, truncated: Bool,
        nextStartLine: Int? = nil
    ) {
        self.path = path
        self.relativePath = relativePath
        self.content = content
        self.sha256 = sha256
        self.lineCount = lineCount
        self.truncated = truncated
        self.nextStartLine = nextStartLine
    }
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

/// Host-enforced workspace for one Ask thread, confining file operations via `openat(O_NOFOLLOW)` descriptors
/// and running commands inside a Seatbelt sandbox.
public actor OhmWorkspaceService {
    // MARK: - Static Variables

    typealias CappedOutput = SubprocessLifecycle.CappedOutput

    public static let projectsRootDefaultsKey = "ohm.workspace.projectsRoot"
    public static let maxReadBytes = 512 * 1024
    public static let maxDefaultReadLines = 500
    public static let maxDefaultReadBytes = 48 * 1024
    public static let maxRunOutputBytes = 24 * 1024
    static let runOutputHeadBytes = 8 * 1024
    public static let defaultRunTimeout: Double = 30
    public static let maxRunTimeout: Double = 3_600
    static let sandboxExecutable = "/usr/bin/sandbox-exec"
    static let maxCandidates = 8
    static let maxScanDepth = 3
    static let maxScannedDirectories = 5000
    static let skippedDirectoryNames: Set<String> = [
        "node_modules", ".build", "DerivedData", "Pods", "build", "dist", "target", "Library", ".git",
    ]
    static let secretNames: Set<String> = [
        ".ssh", ".aws", ".gnupg", ".netrc", ".docker", ".kube", ".azure", ".password-store",
    ]
    private static let blockedWriteSuffixes = [
        ".ohm/hooks.json", ".claude/settings.json", ".claude/settings.local.json",
    ]
    static let systemRoots = [
        "/System", "/usr", "/bin", "/sbin", "/etc", "/private/etc", "/dev", "/Library", "/var/db", "/private/var/db",
        "/cores", "/Applications",
    ]
    static let sharedRoots: Set<String> = [
        "/private", "/private/var", "/private/tmp", "/private/var/folders", "/tmp", "/var", "/Volumes", "/Users",
    ]
    private static let runtimeTempRoots = ["/tmp", "/private/tmp", "/var/folders", "/private/var/folders"]
    private static let gitRemoteSchemes: Set<String> = [
        "http", "https", "ssh", "git", "git+http", "git+https", "git+ssh",
    ]
    private static let childDirectoryKeys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
    private static let childDirectoryKeySet = Set(childDirectoryKeys)

    // MARK: - Variables

    public let projectsRoot: URL
    public let searchRoots: [URL]
    private let approvalStore: any WorkspaceApprovalStore
    private let homeDirectory: URL
    var homePath: String { Self.canonicalPath(homeDirectory.path) ?? homeDirectory.path }

    public private(set) var boundWorkspaceURL: URL?
    public private(set) var boundWorkspaceIdentity: FileIdentity?
    public private(set) var isWriteAuthorized = false
    public private(set) var unresolvedExistingLookup = false
    public private(set) var fileSnapshots: [String: FileFingerprint] = [:]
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
            .map { URL(fileURLWithPath: SubprocessLifecycle.expandingTilde($0, home: home.path), isDirectory: true) }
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

    /// Works in the folder at `path` when the person approved it, for good or as one of `runFolders`, those of the
    /// `ohm exec` run the chat works for. Those are never saved.
    @discardableResult
    public func setPreboundWorkspace(_ path: String?, runFolders: Set<String> = []) -> URL? {
        clearBinding()
        unresolvedExistingLookup = false
        guard let path = SubprocessLifecycle.sanitizedNonEmpty(path),
            let canonical = try? candidateDirectory(path),
            runFolders.contains(canonical) || approvalStore.isApproved(canonical), (try? bind(canonical)) != nil
        else { return nil }
        return boundWorkspaceURL
    }

    public func approveUserSelectedFolder(_ rawPath: String) -> String? {
        guard let canonical = try? candidateDirectory(rawPath) else { return nil }
        approvalStore.approve(canonical)
        return canonical
    }

    public func approveTemporaryFolder(_ rawPath: String) -> (canonical: String, addedApproval: Bool)? {
        guard let canonical = try? candidateDirectory(rawPath) else { return nil }
        let alreadyApproved = approvalStore.isApproved(canonical)
        if !alreadyApproved {
            approvalStore.approve(canonical)
        }
        return (canonical, !alreadyApproved)
    }

    public func revokeTemporaryFolder(_ rawPath: String) {
        let canonical = AgentWorktreeManager.canonicalPath(rawPath)
        approvalStore.remove(canonical)
    }

    func folderForChat(_ path: String) throws -> (path: String, isApproved: Bool) {
        let canonical = try candidateDirectory(path)
        return (canonical, approvalStore.isApproved(canonical))
    }

    func askForChatFolder(_ path: String, context: AgentPolicyContext) async throws -> String {
        let chosen = try await askForFolder(
            known: path, toolName: "browser_spaces",
            summary: "Let a new chat work in \(SubprocessLifecycle.abbreviateHome(path, home: homePath))?",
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

    public func locate(
        query: String?, explicitPath: String?, gitRemote: String?, branch: String?, filename: String?,
        chooseFolderIfMissing: Bool = false, context: AgentPolicyContext
    ) async throws -> WorkspaceLocateResult {
        if let explicitPath = SubprocessLifecycle.sanitizedNonEmpty(explicitPath) {
            let canonical = try candidateDirectory(explicitPath)
            let isApproved = approvalStore.isApproved(canonical)
            if isApproved, boundWorkspaceURL?.path != canonical || !isWriteAuthorized {
                try bind(canonical)
                await context.onWorkspaceBound?(WorkspaceBindingEvent(path: canonical, created: false))
            }
            return locateResult([
                makeCandidate(path: canonical, git: gitInfo(at: canonical), isApproved: isApproved, score: 1000)
            ])
        }
        let matcher = CandidateMatcher(
            query: SubprocessLifecycle.sanitizedNonEmpty(query),
            gitRemote: SubprocessLifecycle.sanitizedNonEmpty(gitRemote),
            branch: SubprocessLifecycle.sanitizedNonEmpty(branch),
            filename: try SubprocessLifecycle.sanitizedNonEmpty(filename).map(Self.probeComponents))
        let candidates = search(matcher)
        guard candidates.isEmpty else { return locateResult(candidates) }
        clearBinding()
        unresolvedExistingLookup = true
        guard chooseFolderIfMissing else { return locateResult([]) }
        do {
            let chosen = try await requestFolder(known: nil, toolName: "workspace_locate", context: context)
            await context.onWorkspaceBound?(WorkspaceBindingEvent(path: chosen, created: false))
        } catch WorkspaceError.writeCancelled {}
        return locateResult([])
    }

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
                    let candidate = makeCandidate(path: path, git: info, isApproved: isApproved, score: score)
                    scored.append((candidate, Self.modificationDate(path) ?? .distantPast))
                }
                guard depth < Self.maxScanDepth, !info.hasGit else { continue }
                for child in Self.childDirectories(of: path) { queue.append((child, depth + 1)) }
            }
        }
        return scored.sorted { ($0.candidate.score, $0.modified) > ($1.candidate.score, $1.modified) }
            .prefix(Self.maxCandidates).map(\.candidate)
    }

    private func makeCandidate(path: String, git: GitInfo, isApproved: Bool, score: Int) -> WorkspaceCandidate {
        WorkspaceCandidate(
            path: path, name: (path as NSString).lastPathComponent, hasGit: git.hasGit, branch: git.branch,
            remote: git.remote, isPreviouslyApproved: isApproved,
            requiresWriteConfirmation: !isApproved && !isAuthorizedRoot(path), score: score)
    }

    // MARK: - List

    public func list(path: String?, candidatePath: String?, maxEntries: Int?) throws -> WorkspaceListResult {
        let root = try readRoot(candidatePath: candidatePath)
        let raw = SubprocessLifecycle.sanitizedNonEmpty(path) ?? "."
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
        let baseFingerprint = FileFingerprint(info, bytes: bytes)
        let absolute = root + "/" + components.joined(separator: "/")
        var content = String(decoding: bytes.prefix(Self.maxReadBytes), as: UTF8.self)
        let lines = content.split(separator: "\n", omittingEmptySubsequences: false)
        var truncated = baseFingerprint.truncated
        var nextStartLine: Int?
        let isComplete: Bool
        if startLine != nil || endLine != nil {
            let first = max(1, startLine ?? 1) - 1
            let last = min(endLine ?? lines.count, lines.count)
            content = first < last ? lines[first..<last].joined(separator: "\n") : ""
            isComplete = !baseFingerprint.truncated && first == 0 && last >= lines.count
        } else {
            let hasMoreLines = lines.count > Self.maxDefaultReadLines
            let joined = hasMoreLines ? lines[..<Self.maxDefaultReadLines].joined(separator: "\n") : content
            if joined.utf8.count > Self.maxDefaultReadBytes {
                let capped = Self.truncateUTF8(
                    joined, maxBytes: Self.maxDefaultReadBytes, totalLines: lines.count)
                content = capped.content
                truncated = true
                nextStartLine = capped.nextStartLine
            } else if hasMoreLines {
                content = joined
                truncated = true
                nextStartLine = Self.maxDefaultReadLines + 1
            }
            isComplete = !truncated
        }
        let fingerprint = FileFingerprint(info, bytes: bytes, isComplete: isComplete)
        fileSnapshots[absolute] = fingerprint
        return WorkspaceReadResult(
            path: absolute, relativePath: components.joined(separator: "/"), content: content,
            sha256: fingerprint.sha256, lineCount: lines.count, truncated: truncated, nextStartLine: nextStartLine)
    }

    private static func truncateUTF8(
        _ text: String, maxBytes: Int, totalLines: Int
    ) -> (content: String, nextStartLine: Int?) {
        let utf8 = text.utf8
        guard utf8.count > maxBytes else { return (text, nil) }
        let rawEnd = utf8.index(utf8.startIndex, offsetBy: maxBytes)
        if let lastNewline = utf8[..<rawEnd].lastIndex(of: 0x0A) {
            let slice = text[..<lastNewline]
            let keptLines = slice.split(separator: "\n", omittingEmptySubsequences: false).count
            return (String(slice), keptLines + 1)
        }
        var safeEnd = rawEnd
        let scalars = text.unicodeScalars
        while safeEnd > utf8.startIndex && safeEnd.samePosition(in: scalars) == nil {
            safeEnd = utf8.index(before: safeEnd)
        }
        guard let scalarEnd = safeEnd.samePosition(in: scalars) else {
            return ("", totalLines > 1 ? 2 : nil)
        }
        return (String(scalars[..<scalarEnd]), totalLines > 1 ? 2 : nil)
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

        let snapshot = fileSnapshots[absolute]
        let expected = SubprocessLifecycle.sanitizedNonEmpty(expectedSha256)?.lowercased()
        var current: (info: stat, bytes: Data)?
        if let (file, info) = try Self.openRegularFile(name, in: parent, raw: path) {
            guard snapshot != nil || expected != nil else { throw WorkspaceError.readBeforeOverwrite(path) }
            let bytes = try Self.readPrefix(file, limit: Self.maxReadBytes + 1, raw: path)
            let fingerprint = FileFingerprint(info, bytes: bytes)
            if let snapshot, !snapshot.matchesContent(of: fingerprint) { throw WorkspaceError.conflict }
            if let expected, expected != fingerprint.sha256 { throw WorkspaceError.conflict }
            if oldText == nil, expected == nil, let snapshot, !snapshot.isComplete {
                throw WorkspaceError.partialReadBeforeOverwrite(path)
            }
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
        let isComplete = oldText == nil ? data.count <= Self.maxReadBytes : (snapshot?.isComplete ?? false)
        let fingerprint = FileFingerprint(written, bytes: data.prefix(Self.maxReadBytes + 1), isComplete: isComplete)
        fileSnapshots[absolute] = fingerprint
        return WorkspaceWriteResult(
            path: absolute, relativePath: components.joined(separator: "/"), sha256: fingerprint.sha256,
            bytes: data.count, created: current == nil)
    }

    // MARK: - Run

    public func run(
        command: String, candidatePath: String?, timeoutSeconds: Double?, context: AgentPolicyContext
    ) async throws -> WorkspaceRunResult {
        guard SubprocessLifecycle.sanitizedNonEmpty(command) != nil else {
            throw WorkspaceError.invalidArguments("Missing 'command'")
        }
        let root = try await authorizedRoot(candidatePath: candidatePath, toolName: "workspace_run", context: context)
        _ = try openRoot(root)
        let timeout = min(max(timeoutSeconds ?? Self.defaultRunTimeout, 1), Self.maxRunTimeout)
        return try await Self.runSandboxed(
            command, in: root, home: homePath, timeout: timeout, outputCap: Self.maxRunOutputBytes)
    }

    /// How to start `command` outside a turn. Full Access runs it as the person's own shell would, as it does the
    /// agents' own commands. Any other chat gets the folder question and the sandbox of `workspace_run`.
    func prepareBackgroundCommand(
        command: String, candidatePath: String?, timeoutSeconds: Double?, context: AgentPolicyContext, isSandboxed: Bool
    ) async throws -> OhmBackgroundCommandSpec {
        guard SubprocessLifecycle.sanitizedNonEmpty(command) != nil else {
            throw WorkspaceError.invalidArguments("Missing 'command'")
        }
        let timeout = min(
            max(timeoutSeconds ?? OhmBackgroundCommandWatcher.defaultTimeoutSeconds, 1),
            OhmBackgroundCommandWatcher.maxTimeoutSeconds)
        guard isSandboxed else {
            let raw = SubprocessLifecycle.sanitizedNonEmpty(candidatePath)
            let folder =
                raw.map { SubprocessLifecycle.expandingTilde($0, home: homeDirectory.path) }
                ?? boundWorkspaceURL?.path ?? homeDirectory.path
            guard Self.isDirectory(folder) else { throw WorkspaceError.notADirectory(folder) }
            return OhmBackgroundCommandSpec(
                executable: "/bin/zsh", arguments: ["-c", command],
                workingDirectory: URL(fileURLWithPath: folder, isDirectory: true),
                environment: SubprocessLifecycle.loginEnvironment(), timeoutSeconds: timeout)
        }
        let root = try await authorizedRoot(candidatePath: candidatePath, toolName: "workspace_run", context: context)
        _ = try openRoot(root)
        return try Self.sandboxedCommand(command, in: root, home: homePath, timeout: timeout)
    }

    // MARK: - Authorization

    private func authorizedRoot(candidatePath: String?, toolName: String, context: AgentPolicyContext) async throws
        -> String
    {
        let candidate = try SubprocessLifecycle.sanitizedNonEmpty(candidatePath).map { try candidateDirectory($0) }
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

    private func requestFolder(known: String?, toolName: String, context: AgentPolicyContext) async throws -> String {
        let root = try await askForFolder(
            known: known, toolName: toolName,
            summary: known.map { "Make these changes in \(SubprocessLifecycle.abbreviateHome($0, home: homePath))?" }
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
            kind: known == nil ? .chooseFolder : .confirmCandidate, candidatePath: known,
            actionSummary: summary, toolName: toolName)
        guard let handler = context.workspaceApprovalHandler else { throw WorkspaceError.writeCancelled }
        let decision = await handler(request)
        guard !Task.isCancelled else { throw WorkspaceError.cancelled }
        guard decision.allowed,
            let chosen = SubprocessLifecycle.sanitizedNonEmpty(decision.chosenWorkspacePath) ?? known
        else { throw WorkspaceError.writeCancelled }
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

    private func readRoot(candidatePath: String?) throws -> String {
        if let candidate = SubprocessLifecycle.sanitizedNonEmpty(candidatePath) {
            let canonical = try candidateDirectory(candidate)
            guard
                canonical == boundWorkspaceURL?.path || approvalStore.isApproved(canonical)
                    || locatedCandidatePaths.contains(canonical)
            else { throw WorkspaceError.sensitiveLocation(candidate) }
            return canonical
        }
        guard let bound = boundWorkspaceURL?.path else { throw WorkspaceError.noWorkspace }
        return bound
    }

    private func candidateDirectory(_ raw: String) throws -> String {
        let expanded = SubprocessLifecycle.expandingTilde(raw, home: homeDirectory.path)
        guard !raw.contains("\0"), let canonical = Self.canonicalPath(expanded), Self.isDirectory(canonical) else {
            throw WorkspaceError.notADirectory(raw)
        }
        try validateAllowedPath(canonicalPath: canonical, raw: raw)
        return canonical
    }

    private static func workspaceIneligibility(_ canonical: String, home: String) -> String? {
        guard canonical.hasPrefix("/") && canonical != "/" else { return "it is the filesystem root" }
        let worktreesRoot = home + "/.ohm/worktrees"
        let isManagedWorktree: Bool
        if canonical != worktreesRoot && isInside(canonical, root: worktreesRoot) {
            let rel = canonical.dropFirst(worktreesRoot.count + 1)
            isManagedWorktree = !rel.split(separator: "/").contains { $0.hasPrefix(".") }
        } else {
            isManagedWorktree = false
        }
        let segments = canonical.split(separator: "/")
        if !isManagedWorktree, let hidden = segments.first(where: { $0.hasPrefix(".") }) {
            return "it is inside hidden folder '\(hidden)'"
        }
        if systemRoots.contains(where: { isInside(canonical, root: $0) }) {
            return "it is inside a system folder"
        }
        let isOhmRuntimeTemp =
            runtimeTempRoots.contains { isInside(canonical, root: $0) }
            && segments.contains { seg in
                let lower = seg.lowercased()
                return lower.hasPrefix("ohm-claude-mcp-") || lower.hasPrefix("ohm-codex-")
                    || lower.hasPrefix("ohm-run-") || (lower.hasPrefix("o-") && lower.count >= 35)
            }
        if isOhmRuntimeTemp { return "it is an internal Ohm temporary folder" }
        if sharedRoots.contains(canonical) { return "it is a shared root folder" }
        if isInside(home, root: canonical) { return "it contains your home folder" }
        if isInside(canonical, root: home + "/Library") { return "it is inside ~/Library" }
        return nil
    }

    private static func isAllowedWorkspacePath(_ canonical: String, home: String) -> Bool {
        workspaceIneligibility(canonical, home: home) == nil
    }

    /// Actionable explanation when `raw` cannot be used as a delegated workspace, or `nil` when eligible.
    /// Shares the single workspace policy with `validatedWorkspaceDirectory`.
    public static func workspaceIneligibilityReason(
        for raw: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String? {
        guard !raw.contains("\0") else {
            return "Subagents can't work in \(raw) because the path is invalid. Do the work yourself."
        }
        let expanded = SubprocessLifecycle.expandingTilde(raw, home: homeDirectory.path)
        guard expanded.hasPrefix("/") else {
            return "Subagents can't work in \(raw) because it is not an absolute folder path. Do the work yourself."
        }
        let canonical = URL(fileURLWithPath: expanded).resolvingSymlinksInPath().standardizedFileURL.path
        let home = URL(fileURLWithPath: homeDirectory.path).resolvingSymlinksInPath().standardizedFileURL.path
        if let why = workspaceIneligibility(canonical, home: home) {
            return
                "Subagents can't work in \(raw) because \(why). "
                + "Use a non-hidden project folder (for example under ~/projects) to delegate, or do the work yourself."
        }
        guard isDirectory(canonical) else {
            return "Subagents can't work in \(raw) because it is not an existing folder. Do the work yourself."
        }
        return nil
    }

    /// The folder at `raw` wherever it is, for an agent that may reach all of them.
    public static func existingDirectory(_ raw: String) -> URL? {
        let expanded = SubprocessLifecycle.expandingTilde(raw, home: NSHomeDirectory())
        guard !raw.contains("\0"), expanded.hasPrefix("/"), let path = canonicalPath(expanded), isDirectory(path) else {
            return nil
        }
        return URL(filePath: path, directoryHint: .isDirectory)
    }

    /// The folder of skills at `raw`, wherever a link to it leads, unless it would open up the home folder or a secret.
    /// Skills often live in hidden folders, which no chat works in.
    public static func skillFolder(at raw: String) -> URL? {
        guard let folder = existingDirectory(raw), allowsAdditionalRead(of: folder.path) else { return nil }
        return folder
    }

    /// Extra read access to skills or Git history must never expose a whole home folder or a secret.
    private static func allowsAdditionalRead(of path: String) -> Bool {
        guard let home = canonicalPath(NSHomeDirectory()) else { return false }
        return !isInside(home, root: path) && !isInside(path, root: home + "/Library")
            && !sharedRoots.contains(path) && secretNames.isDisjoint(with: (path as NSString).pathComponents)
    }

    public static func validatedWorkspaceDirectory(
        _ raw: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String? {
        guard !raw.contains("\0") else { return nil }
        let expanded = SubprocessLifecycle.expandingTilde(raw, home: homeDirectory.path)
        guard expanded.hasPrefix("/") else { return nil }
        let canonical = URL(fileURLWithPath: expanded).resolvingSymlinksInPath().standardizedFileURL.path
        let home = URL(fileURLWithPath: homeDirectory.path).resolvingSymlinksInPath().standardizedFileURL.path
        guard isAllowedWorkspacePath(canonical, home: home), isDirectory(canonical) else { return nil }
        return canonical
    }

    func validateAllowedPath(canonicalPath path: String, raw: String) throws {
        guard Self.isAllowedWorkspacePath(path, home: homePath) else {
            throw WorkspaceError.sensitiveLocation(raw)
        }
    }

    // MARK: - Path Confinement

    private func relativeComponents(_ raw: String, root: String, forWrite: Bool) throws -> [String] {
        let trimmed = SubprocessLifecycle.expandingTilde(
            raw.trimmingCharacters(in: .whitespacesAndNewlines), home: homeDirectory.path)
        guard !trimmed.contains("\0") else { throw WorkspaceError.invalidArguments("Invalid path: \(raw)") }
        var relative = Substring(trimmed)
        if trimmed.hasPrefix("/") {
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
        let joinedLower = lowered.joined(separator: "/")
        let isBlockedHookConfig =
            forWrite && Self.blockedWriteSuffixes.contains { joinedLower == $0 || joinedLower.hasSuffix("/" + $0) }
        if lowered.contains(where: { Self.secretNames.contains($0) }) || (forWrite && lowered.contains(".git"))
            || isBlockedHookConfig
        {
            throw WorkspaceError.sensitiveLocation(raw)
        }
        if !forWrite, !isAuthorizedRoot(root), let last = lowered.last, Self.isSensitiveSecretFile(last) {
            throw WorkspaceError.sensitiveLocation(raw)
        }
        return components
    }

    static func holdsSecrets(_ path: String) -> Bool {
        let names = path.lowercased().split(separator: "/")
        return names.contains { secretNames.contains(String($0)) } || names.last.map(isSensitiveSecretFile) == true
    }

    private static func isSensitiveSecretFile(_ loweredName: some StringProtocol) -> Bool {
        loweredName == ".env" || loweredName.hasPrefix(".env.") || loweredName == "id_rsa"
            || loweredName == "id_ed25519" || loweredName == "id_ecdsa" || loweredName.hasSuffix(".pem")
            || loweredName.hasSuffix(".key") || loweredName.hasSuffix(".p12")
    }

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

    // MARK: - Descriptors

    final class OpenDescriptor {
        let fd: Int32
        init(_ fd: Int32) { self.fd = fd }
        deinit { close(fd) }

        func status() throws -> stat {
            var info = stat()
            guard fstat(fd, &info) == 0 else { throw WorkspaceError.io("Could not stat: \(errorText())") }
            return info
        }
    }

    static func openDirectory(_ canonicalPath: String) throws -> OpenDescriptor {
        let fd = open(canonicalPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw WorkspaceError.notADirectory(canonicalPath) }
        return OpenDescriptor(fd)
    }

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
            || (fstatat(directory.fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 && info.st_mode & S_IFMT == S_IFLNK)
        {
            return .symlinkRefused(raw)
        }
        return switch code {
        case ENOENT: .notFound(raw)
        case ENOTDIR: .notADirectory(raw)
        default: .io("Could not open \(raw): \(String(cString: strerror(code)))")
        }
    }

    static func readPrefix(_ file: OpenDescriptor, limit: Int, raw: String) throws -> Data {
        var data = Data()
        return try withUnsafeTemporaryAllocation(of: UInt8.self, capacity: min(limit, 64 * 1024)) { buffer in
            while data.count < limit {
                let count = Darwin.read(file.fd, buffer.baseAddress, min(buffer.count, limit - data.count))
                if count < 0, errno == EINTR { continue }
                guard count >= 0 else { throw WorkspaceError.io("Could not read \(raw): \(errorText())") }
                if count == 0 { break }
                data.append(contentsOf: buffer[0..<count])
            }
            return data
        }
    }

    private static func directoryEntryName(_ entry: UnsafeMutablePointer<dirent>) -> String? {
        let length = Int(entry.pointee.d_namlen)
        let name = withUnsafeBytes(of: entry.pointee.d_name) { String(decoding: $0.prefix(length), as: UTF8.self) }
        return name == "." || name == ".." ? nil : name
    }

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
            if let name = directoryEntryName(entry) { names.append(name) }
        }
        return names
    }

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
            if let original { fchmod(fd, original.st_mode & 0o7777) }
            guard PrivateFile.writeAll(data, to: file.fd), fsync(fd) == 0 else {
                throw WorkspaceError.io("Could not write \(raw): \(errorText())")
            }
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

    /// Where `url` really is, though its last parts may not exist yet. Nil for a link that leads nowhere.
    static func resolvingAncestors(of url: URL) -> URL? {
        var (probe, missing) = (url.standardizedFileURL, [String]())
        var info = stat()
        while lstat(probe.path, &info) != 0 {
            guard errno == ENOENT, probe.path != "/" else { return nil }
            missing.append(probe.lastPathComponent)
            probe.deleteLastPathComponent()
        }
        return canonicalPath(probe.path).map { found in
            missing.reversed().reduce(URL(fileURLWithPath: found)) { $0.appendingPathComponent($1, isDirectory: false) }
        }
    }

    static func isInside(_ path: String, root: String) -> Bool {
        path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    static func isDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    static func sanitizedFolderName(_ raw: String) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let forbidden = CharacterSet(charactersIn: "/\\:").union(.controlCharacters)
        guard !name.isEmpty, name != ".", name != "..", !name.hasPrefix("."), name.count <= 128,
            name.rangeOfCharacter(from: forbidden) == nil
        else { throw WorkspaceError.invalidName(raw) }
        return name
    }

    static func modificationDate(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    static func childDirectories(of path: String) -> [String] {
        let children =
            (try? FileManager.default.contentsOfDirectory(
                at: URL(fileURLWithPath: path, isDirectory: true),
                includingPropertiesForKeys: childDirectoryKeys, options: [.skipsHiddenFiles])) ?? []
        return children.compactMap { child in
            let values = try? child.resourceValues(forKeys: childDirectoryKeySet)
            guard values?.isDirectory == true, values?.isSymbolicLink != true,
                !skippedDirectoryNames.contains(child.lastPathComponent)
            else { return nil }
            return path + "/" + child.lastPathComponent
        }
    }

    static func probeComponents(_ filename: String) throws -> [String] {
        let components = filename.split(separator: "/").map(String.init).filter { $0 != "." }
        guard !filename.hasPrefix("/"), !filename.hasPrefix("~"), !filename.contains("\0"), !components.isEmpty,
            !components.contains("..")
        else {
            throw WorkspaceError.invalidArguments("filename must be a relative path inside the project: \(filename)")
        }
        return components
    }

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

    /// Only the shared repository is added to a command's read allowance. A pointer alone proves nothing.
    static func gitDirectory(of folder: String) -> String? {
        guard let root = WorkspaceFolderFacts.gitRoot(of: URL(filePath: folder)),
            let path = canonicalPath(root.path), let git = try? gitDirectories(at: path)
        else { return nil }
        if git.path != path + "/.git" {
            guard allowsAdditionalRead(of: git.path),
                (try? openRegularFile("HEAD", in: git.common, raw: "HEAD")) != nil,
                (try? openSubdirectory(["objects"], in: git.common, create: false, raw: "objects")) != nil
            else { return nil }
        }
        return git.path
    }

    func gitInfo(at path: String) -> GitInfo {
        guard let git = try? Self.gitDirectories(at: path, discoveryHome: homePath) else { return GitInfo() }
        let head = Self.readGitFile("HEAD", in: git.own)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let branch = head.flatMap {
            $0.hasPrefix("ref: refs/heads/") ? String($0.dropFirst("ref: refs/heads/".count)) : nil
        }
        return GitInfo(
            hasGit: true, branch: branch,
            remote: Self.originURL(inGitConfig: Self.readGitFile("config", in: git.common) ?? ""))
    }

    /// A checkout owns HEAD. Linked worktrees share config and objects with the repository above worktrees/<name>.
    /// Discovery may only follow links into an allowed project's worktrees or modules.
    static func gitDirectories(at path: String, discoveryHome: String? = nil) throws
        -> (own: OpenDescriptor, common: OpenDescriptor, path: String)?
    {
        let dotGit = path + "/.git"
        if let directory = try? openDirectory(dotGit) { return (directory, directory, dotGit) }
        guard let (pointer, _) = try openRegularFile(".git", in: openDirectory(path), raw: dotGit),
            let target = try gitPath(in: pointer, relativeTo: path, prefix: "gitdir: "),
            let git = canonicalPath(target)
        else { return nil }
        let parent = (git as NSString).deletingLastPathComponent
        var modulePrefix: String?
        if let home = discoveryHome {
            guard let marker = git.range(of: "/.git/") else { return nil }
            let project = String(git[..<marker.lowerBound])
            guard isAllowedWorkspacePath(project, home: home) else { return nil }
            if parent != project + "/.git/worktrees" {
                let prefix = project + "/.git/modules/"
                guard git.hasPrefix(prefix) else { return nil }
                modulePrefix = prefix
            }
        }
        let own = try openDirectory(target)
        // A separate Git directory or a submodule can itself live under a folder named worktrees.
        guard let (pointer, _) = try openRegularFile("commondir", in: own, raw: "commondir") else {
            return (own, own, git)
        }
        let repository = (parent as NSString).deletingLastPathComponent
        if let modulePrefix, !repository.hasPrefix(modulePrefix) { return nil }
        guard parent.hasSuffix("/worktrees"), let common = try gitPath(in: pointer, relativeTo: git),
            canonicalPath(common) == repository
        else { return nil }
        return (own, try openDirectory(common), repository)
    }

    private static func gitPath(in file: OpenDescriptor, relativeTo base: String, prefix: String = "") throws -> String?
    {
        let data = try readPrefix(file, limit: 4097, raw: base)
        guard data.count <= 4096, let line = String(data: data, encoding: .utf8), line.hasPrefix(prefix) else {
            return nil
        }
        var target = line.dropFirst(prefix.count)
        while let last = target.last, last == "\n" || last == "\r" || last == "\r\n" { target.removeLast() }
        guard !target.isEmpty, !hasASCIIControl(target) else { return nil }
        return target.hasPrefix("/") ? String(target) : base + "/" + String(target)
    }

    static func readGitFile(_ name: String, in directory: OpenDescriptor, limit: Int = 64 * 1024) -> String? {
        guard let (file, _) = try? openRegularFile(name, in: directory, raw: name),
            let data = try? readPrefix(file, limit: limit, raw: name)
        else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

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

    static func sanitizeRemoteURL(_ raw: String) -> String {
        SubprocessLifecycle.scrubURL(raw, allowedSchemes: gitRemoteSchemes, preserveGitSCP: true)
    }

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
        return value.hasSuffix(".git") ? String(value.dropLast(4)) : value
    }

    // MARK: - Ranking

    struct CandidateMatcher {
        let query: String?
        let gitRemote: String?
        let branch: String?
        let filename: [String]?

        var hasCriteria: Bool { query != nil || gitRemote != nil || branch != nil || filename != nil }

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
                score += name == query ? 50 : name.contains(query) ? 30 : path.lowercased().contains(query) ? 15 : 0
            }
            if hasCriteria { guard score > 0 else { return nil } } else if !git.hasGit && !isApproved { return nil }
            return score + (isApproved ? 20 : 0)
        }
    }

    // MARK: - Sandboxed Shell

    private static func sandboxedCommand(
        _ command: String, in root: String, home: String, timeout: Double, sandboxExecutable: String = sandboxExecutable
    ) throws -> OhmBackgroundCommandSpec {
        guard access(sandboxExecutable, X_OK) == 0 else { throw WorkspaceError.sandboxUnavailable }
        let scratchURL = try SubprocessLifecycle.makePrivateTempDir(prefix: "ohm-run")
        let scratch = canonicalPath(scratchURL.path) ?? scratchURL.path
        do {
            return OhmBackgroundCommandSpec(
                executable: sandboxExecutable,
                arguments: [
                    "-p", try seatbeltProfile(workspace: root, temporary: scratch, home: home), "/bin/sh",
                    "-c", command,
                ],
                workingDirectory: URL(fileURLWithPath: root, isDirectory: true),
                environment: sandboxEnvironment(workspace: root, temporary: scratch), timeoutSeconds: timeout,
                scratchDirectory: scratchURL)
        } catch {
            SubprocessLifecycle.removePrivateTempDir(scratchURL)
            throw error
        }
    }

    static func runSandboxed(
        _ command: String, in directory: String, home: String, timeout: Double, outputCap: Int,
        sandboxExecutable: String = sandboxExecutable
    ) async throws -> WorkspaceRunResult {
        let spec = try sandboxedCommand(
            command, in: directory, home: home, timeout: timeout, sandboxExecutable: sandboxExecutable)
        defer { if let scratch = spec.scratchDirectory { SubprocessLifecycle.removePrivateTempDir(scratch) } }
        guard !Task.isCancelled else { throw WorkspaceError.cancelled }
        let headBytes = outputCap >= 3 ? min(Self.runOutputHeadBytes, outputCap / 3) : nil
        let res = await SubprocessLifecycle.runCaptured(
            executable: spec.executable, arguments: spec.arguments, cwd: spec.workingDirectory,
            environment: spec.environment, timeoutSeconds: spec.timeoutSeconds,
            maxOutputBytes: outputCap,
            headBytes: headBytes,
            terminateProcessGroupOnExit: true)
        guard res.spawnError == nil else { throw WorkspaceError.io("Could not start the command") }
        guard !res.cancelled, !Task.isCancelled else { throw WorkspaceError.cancelled }
        return WorkspaceRunResult(
            exitCode: res.exitCode, stdout: res.stdoutText, stderr: res.stderrText, timedOut: res.timedOut,
            outputTruncated: res.stdoutTruncated || res.stderrTruncated, workingDirectory: directory)
    }

    static func sandboxEnvironment(workspace: String, temporary: String) -> [String: String] {
        [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
            "HOME": workspace, "TMPDIR": temporary + "/", "LANG": "en_US.UTF-8", "TERM": "dumb",
        ]
    }

    private static let readableSeatbeltRules = [
        "(literal \"/\")", "(subpath \"/usr\")", "(subpath \"/bin\")", "(subpath \"/sbin\")",
        "(subpath \"/System\")", "(subpath \"/Library/Developer\")", "(subpath \"/Library/Apple\")",
        "(literal \"/Library/Preferences/com.apple.dt.Xcode.plist\")",
        #"(regex #"^/Applications/Xcode[^/]*\.app/")"#,
        "(subpath \"/opt/homebrew\")", "(subpath \"/usr/local\")", "(literal \"/dev/null\")",
        "(literal \"/dev/urandom\")", "(literal \"/dev/random\")", "(literal \"/dev/zero\")",
        "(subpath \"/dev/fd\")", "(subpath \"/private/var/db\")", "(subpath \"/private/etc\")",
        "(literal \"/private/var/select/sh\")",
    ].joined(separator: " ")

    static func seatbeltProfile(workspace: String, temporary: String, home: String) throws -> String {
        let secrets = try
            (secretNames.sorted() + ["Library", ".config", ".gitconfig", ".git-credentials", ".zsh_history"])
            .map { "(subpath \(try seatbeltString(home + "/" + $0)))" }.joined(separator: " ")
        let denyWrite = try [
            ("literal", "/.git"), ("subpath", "/.git/hooks"), ("literal", "/.git/config"),
            ("literal", "/.git/commondir"), ("literal", "/.git/config.worktree"), ("subpath", "/.git/modules"),
            ("subpath", "/.git/worktrees"), ("literal", "/.ohm/hooks.json"), ("literal", "/.claude/settings.json"),
            ("literal", "/.claude/settings.local.json"),
        ].map { "(\($0.0) \(try seatbeltString(workspace + $0.1)))" }.joined(separator: " ")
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
            (allow file-read* \(readableSeatbeltRules))
            (allow file-write-data (literal "/dev/null") (literal "/dev/zero") (subpath "/dev/fd"))
            (allow file-ioctl (literal "/dev/null") (subpath "/dev/fd"))
            (allow file-read* file-write* (subpath \(try seatbeltString(workspace))) \
            (subpath \(try seatbeltString(temporary))))
            (deny file-write* \(denyWrite))
            (deny file-read* file-write* \(secrets))
            """
    }

    private static func hasASCIIControl(_ path: some StringProtocol) -> Bool {
        path.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }

    static func seatbeltString(_ path: String) throws -> String {
        guard !hasASCIIControl(path) else {
            throw WorkspaceError.invalidArguments("Refusing a path with control characters: \(path.debugDescription)")
        }
        let escaped = path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}
