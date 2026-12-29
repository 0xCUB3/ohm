import Foundation
import OhmCore

/// Packs a folder's work (including uncommitted and unpushed changes) to move to another Mac without running hooks.
public actor FolderMover {
    // MARK: - Types

    public enum Failure: Error, Equatable, LocalizedError {
        case needsWholeHistory
        case refused(String)

        public var errorDescription: String? {
            switch self {
            case .needsWholeHistory: "This Mac doesn’t have enough of the repository."
            case .refused(let reason): reason
            }
        }
    }

    private struct Snapshot {
        let commit: String
        let tree: String
        let staged: String?
        let inner: [String]
    }

    // MARK: - Static Variables

    private static let largestPlainFolder = 2 << 30
    private static let leftOut = ["node_modules/", ".venv/", ".build/", ".DS_Store", ".env", ".env.*"]
    private static let skippedPlainDirs: Set<String> = ["node_modules", ".venv", ".build"]
    private static let inProgressStates = [
        "MERGE_HEAD", "rebase-merge", "rebase-apply", "CHERRY_PICK_HEAD", "REVERT_HEAD",
    ]

    // MARK: - Variables

    private let home: String
    private let elsewhere: URL
    private let queue = DispatchSerialQueue(label: "app.ohm.folder-mover", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    // MARK: - Initializers

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, elsewhere: URL) {
        self.home = OhmWorkspaceService.canonicalPath(home.path) ?? home.path
        self.elsewhere = elsewhere
    }

    // MARK: - Actions - Packing

    /// Packs `folder` to `bundle`, including full history when `isWhole` is true.
    public func pack(_ folder: String, withWholeHistory isWhole: Bool, id: UUID, to bundle: URL) async throws
        -> MovedFolder
    {
        guard let folder = OhmWorkspaceService.canonicalPath(folder), OhmWorkspaceService.isDirectory(folder) else {
            throw Failure.refused("The chat’s folder is gone.")
        }
        let git = Git(folder)
        guard let top = try? git("rev-parse", "--show-toplevel"), git.succeeds("rev-parse", "--verify", "HEAD"),
            !git.succeeds("check-ignore", "-q", folder)
        else { return try packPlain(folder, id: id, to: bundle) }
        return try packCheckout(Git(top), folder: folder, isWhole: isWhole, id: id, to: bundle)
    }

    private func packCheckout(_ git: Git, folder: String, isWhole: Bool, id: UUID, to bundle: URL) throws -> MovedFolder
    {
        let directory = try git("rev-parse", "--absolute-git-dir")
        for state in Self.inProgressStates where FileManager.default.fileExists(atPath: directory + "/" + state) {
            throw Failure.refused("Finish or cancel the merge or rebase in “\(name(git.folder))” first.")
        }
        try refuseChangedSubmodules(git)
        let tip = try git("rev-parse", "HEAD")
        let taken = try snapshot(git, tip: tip, id: id)
        let remote = try? git("remote", "get-url", "origin")
        let isPartial = !isWhole && remote != nil
        try refuseUnsentLargeFiles(git, snapshot: taken.commit)
        var refs = [(Self.ref(id, "snapshot"), taken.commit)]
        if let staged = taken.staged { refs.append((Self.ref(id, "staged"), staged)) }
        defer { for (ref, _) in refs { _ = try? git("update-ref", "-d", ref) } }
        for (ref, commit) in refs { _ = try git("update-ref", ref, commit) }
        _ = try git(
            ["bundle", "create", "--quiet", bundle.path] + refs.map(\.0)
                + (isPartial ? ["--not", "--remotes=origin"] : []))
        let root =
            remote == nil
            ? try git("rev-list", "--max-parents=0", "HEAD").split(separator: "\n").last.map(String.init) : nil
        return MovedFolder(
            place: place(git.folder), subfolder: String(folder.dropFirst(git.folder.count).drop { $0 == "/" }),
            snapshot: taken.commit,
            checkout: .init(
                branch: try? git("symbolic-ref", "--quiet", "--short", "HEAD"), tip: tip, staged: taken.staged,
                remote: remote, root: root, isPartial: isPartial),
            leftBehind: secrets(git) + taken.inner)
    }

    private func packPlain(_ folder: String, id: UUID, to bundle: URL) throws -> MovedFolder {
        try refuseLarge(folder)
        let scratch = bundle.deletingLastPathComponent().appending(path: "plain-\(id.uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        _ = try Git(folder)("init", "--quiet", "--bare", scratch.path)
        let git = Git(folder, environment: ["GIT_DIR": scratch.path, "GIT_WORK_TREE": folder])
        try Data(Self.leftOut.joined(separator: "\n").utf8).write(to: scratch.appending(path: "info/exclude"))
        _ = try git("add", "--all")
        if let inner = try git("ls-files", "--stage").split(separator: "\n").first(where: { $0.hasPrefix("160000 ") }) {
            let path = inner.split(separator: "\t").last.map(String.init) ?? ""
            throw Failure.refused("“\(name(folder))” holds other repositories, such as “\(path)”. Choose one of them.")
        }
        let commit = try git("commit-tree", try git("write-tree"), "-m", "Moved by Ohm")
        let ref = Self.ref(id, "snapshot")
        _ = try git("update-ref", ref, commit)
        _ = try git("bundle", "create", "--quiet", bundle.path, ref)
        return MovedFolder(
            place: place(folder), subfolder: "", snapshot: commit, checkout: nil, leftBehind: secrets(git))
    }

    private func snapshot(_ git: Git, tip: String, id: UUID) throws -> Snapshot {
        let index = try git("rev-parse", "--path-format=absolute", "--git-path", "index")
        let copy = index + "-ohm-" + id.uuidString
        defer { for file in [copy, copy + ".lock"] { try? FileManager.default.removeItem(atPath: file) } }
        if FileManager.default.fileExists(atPath: index) {
            try FileManager.default.copyItem(atPath: index, toPath: copy)
        }
        let own = Git(git.folder, environment: ["GIT_INDEX_FILE": copy])
        guard let stagedTree = try? own("write-tree") else {
            throw Failure.refused("Resolve the conflicts in “\(name(git.folder))” first.")
        }
        _ = try own("add", "--all", "--", ":/")
        let modules = try? own("config", "--file", git.folder + "/.gitmodules", "--get-regexp", #"\.path$"#)
        let known =
            try gitlinks(git, in: tip)
            + (modules ?? "").split(separator: "\n").map { String($0.drop { $0 != " " }.dropFirst()) }
        let inner = try gitlinks(own, in: own("write-tree")).filter { !known.contains($0) }
        for path in inner { _ = try own("rm", "--cached", "--quiet", "--", path) }
        let tree = try own("write-tree")
        let staged =
            try stagedTree == git("rev-parse", tip + "^{tree}")
            ? nil : own("commit-tree", stagedTree, "-p", tip, "-m", "Staged when Ohm moved the chat")
        return Snapshot(
            commit: try own("commit-tree", tree, "-p", tip, "-m", "Moved by Ohm"), tree: tree, staged: staged,
            inner: inner)
    }

    // MARK: - Actions - Unpacking

    /// Restores `bundle` on disk and returns the folder path where the chat should continue.
    public func unpack(
        _ moved: MovedFolder, id: UUID, from bundle: URL, checkouts: [String],
        isBusy: @Sendable (String) async -> Bool = { _ in false }
    ) async throws -> String {
        func populateNewFolder(_ body: (Git, URL) throws -> Void) throws -> String {
            let folder = try newFolder(at: moved.place)
            do {
                try body(try start(folder, id: id, bundle: bundle, moved: moved), folder)
                return folder.path
            } catch {
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
        }
        guard let checkout = moved.checkout else {
            return try populateNewFolder { git, folder in
                _ = try git("reset", "--quiet", "--hard", moved.snapshot)
                try FileManager.default.removeItem(at: folder.appending(path: ".git"))
            }
        }
        let top: String
        if let repository = repository(of: checkout, among: checkouts + [home + "/" + moved.place]) {
            top = try await place(moved, checkout, id: id, bundle: bundle, in: repository, isBusy: isBusy)
        } else {
            guard !checkout.isPartial else { throw Failure.needsWholeHistory }
            top = try populateNewFolder { git, _ in
                if let remote = checkout.remote { _ = try git("remote", "add", "origin", remote) }
                if let branch = checkout.branch {
                    _ = try git("symbolic-ref", "HEAD", "refs/heads/" + branch)
                    _ = try git("update-ref", "refs/heads/" + branch, checkout.tip)
                } else {
                    _ = try git("update-ref", "--no-deref", "HEAD", checkout.tip)
                }
                try fill(git, with: moved, checkout)
                forget(id, in: git)
            }
        }
        return moved.subfolder.isEmpty ? top : top + "/" + moved.subfolder
    }

    private func place(
        _ moved: MovedFolder, _ checkout: MovedFolder.Checkout, id: UUID, bundle: URL, in repository: Git,
        isBusy: @Sendable (String) async -> Bool
    ) async throws -> String {
        if !repository.succeeds("bundle", "verify", "--quiet", bundle.path) {
            _ = try? repository("fetch", "--quiet", "--no-recurse-submodules", "origin")
            guard repository.succeeds("bundle", "verify", "--quiet", bundle.path) else {
                throw checkout.isPartial
                    ? Failure.needsWholeHistory : Failure.refused("The folder didn’t arrive whole.")
            }
        }
        defer { forget(id, in: repository) }
        try fetch(moved, id: id, bundle: bundle, into: repository)
        let worktrees = try worktrees(of: repository)
        let kept = Self.keptRef(checkout.branch)
        if let branch = checkout.branch, let own = worktrees.first(where: { $0.branch == branch }) {
            let git = Git(own.folder)
            if await !isBusy(own.folder), try takes(git, moved, checkout, kept: kept) {
                _ = try git("add", "--all", "--", ":/")
                try fill(git, with: moved, checkout)
                return own.folder
            }
        }
        let branch = try checkout.branch.map { try freeBranch($0, tip: checkout.tip, repository, worktrees) }
        let folder = try newFolder(
            at: nil, name: name(repository.folder) + (branch.map { "-" + $0.replacing("/", with: "-") } ?? ""))
        try FileManager.default.removeItem(at: folder)
        do {
            _ = try repository(
                ["worktree", "add", "--quiet", "--no-checkout"]
                    + (branch.map { ["-B", $0] } ?? ["--detach"]) + [folder.path, checkout.tip])
            try fill(Git(folder.path), with: moved, checkout)
        } catch {
            _ = try? repository("worktree", "remove", "--force", folder.path)
            throw error
        }
        return folder.path
    }

    private func takes(_ git: Git, _ moved: MovedFolder, _ checkout: MovedFolder.Checkout, kept: String) throws -> Bool
    {
        let head = try git("rev-parse", "HEAD")
        guard git.succeeds("merge-base", "--is-ancestor", head, checkout.tip),
            let now = try? snapshot(git, tip: head, id: UUID())
        else { return false }
        let isClean = now.tree == (try git("rev-parse", head + "^{tree}")) && now.staged == nil
        guard isClean || now.tree == (try? git("rev-parse", "--verify", "--quiet", kept + "^{tree}")) else {
            return false
        }
        let ignored = Set(
            try git("ls-files", "-z", "--others", "--ignored", "--exclude-standard").split(separator: "\0"))
        return try ignored.isEmpty
            || ignored.isDisjoint(
                with: git("ls-tree", "-r", "-z", "--name-only", "--full-tree", moved.snapshot).split(separator: "\0"))
    }

    private func freeBranch(
        _ branch: String, tip: String, _ repository: Git, _ worktrees: [(folder: String, branch: String?)]
    ) throws -> String {
        for attempt in 0... {
            let name = attempt == 0 ? branch : "\(branch)-moved" + (attempt == 1 ? "" : "-\(attempt)")
            guard !worktrees.contains(where: { $0.branch == name }) else { continue }
            let own = try? repository("rev-parse", "--verify", "--quiet", "refs/heads/" + name)
            if own.map({ repository.succeeds("merge-base", "--is-ancestor", $0, tip) }) ?? true { return name }
        }
        return branch
    }

    private func fill(_ git: Git, with moved: MovedFolder, _ checkout: MovedFolder.Checkout) throws {
        _ = try git("reset", "--quiet", "--hard", moved.snapshot)
        _ = try git("reset", "--quiet", "--mixed", checkout.tip)
        if let staged = checkout.staged { _ = try git("read-tree", staged) }
        _ = try? git("update-index", "--quiet", "--refresh")
        if FileManager.default.fileExists(atPath: git.folder + "/.gitmodules") {
            _ = try? git("submodule", "update", "--quiet", "--init", "--recursive")
        }
        if try !git("ls-files", ":(attr:filter=lfs)").isEmpty { _ = try? git("lfs", "pull") }
    }

    private func forget(_ id: UUID, in git: Git) {
        for name in ["snapshot", "staged"] { _ = try? git("update-ref", "-d", Self.ref(id, name)) }
    }

    private func start(_ folder: URL, id: UUID, bundle: URL, moved: MovedFolder) throws -> Git {
        let git = Git(folder.path)
        _ = try git("init", "--quiet")
        try fetch(moved, id: id, bundle: bundle, into: git)
        return git
    }

    private func fetch(_ moved: MovedFolder, id: UUID, bundle: URL, into git: Git) throws {
        _ = try git(
            "fetch", "--quiet", "--no-tags", "--no-recurse-submodules", bundle.path,
            "+refs/ohm/move/\(id)/*:refs/ohm/move/\(id)/*")
        for (name, commit) in [("snapshot", Optional(moved.snapshot)), ("staged", moved.checkout?.staged)] {
            guard let commit else { continue }
            let line = try git("rev-list", "--parents", "-n", "1", Self.ref(id, name))
            guard line == ([commit] + (moved.checkout.map { [$0.tip] } ?? [])).joined(separator: " ") else {
                throw Failure.refused("The folder didn’t arrive as it was sent.")
            }
        }
    }

    // MARK: - Actions - After

    public func keep(_ moved: MovedFolder, in folder: String) {
        guard let checkout = moved.checkout else { return }
        _ = try? Git(folder)("update-ref", Self.keptRef(checkout.branch), moved.snapshot)
    }

    // MARK: - Actions - Worktrees

    /// Creates a clean isolated worktree under `elsewhere` pinned strictly to the exact commit SHA `baseCommit`.
    /// Never modifies the repository's primary checkout, index, or current branch.
    public func createWorktree(
        in repoPath: String,
        baseCommit: String,
        branch: String? = nil,
        name folderName: String? = nil
    ) async throws -> String {
        guard DelegatedGitTransfer.isValidCommitSHA(baseCommit) else {
            throw Failure.refused("Invalid commit SHA: “\(baseCommit)”.")
        }
        guard OhmWorkspaceService.isDirectory(repoPath) else {
            throw Failure.refused("“\(repoPath)” is not a directory.")
        }
        let canonicalRepo = AgentWorktreeManager.canonicalPath(repoPath)
        let topLevel = try await Git(canonicalRepo).runAsync(["rev-parse", "--show-toplevel"])
        let canonicalTopLevel = AgentWorktreeManager.canonicalPath(topLevel)
        guard AgentWorktreeManager.isInsideOrEqual(canonicalTopLevel, root: canonicalRepo) else {
            throw Failure.refused("Repository root lies outside the authorized workspace.")
        }
        let repository = Git(canonicalTopLevel)
        guard (try? await repository.runAsync(["cat-file", "-e", "\(baseCommit)^{commit}"])) != nil else {
            throw Failure.refused("Commit \(baseCommit.prefix(12)) isn’t available in “\(name(repository.folder))”.")
        }
        if let branch {
            guard DelegatedGitTransfer.hasSafeRefSyntax(branch), branch != "HEAD",
                (try? await repository.runAsync(["check-ref-format", "refs/heads/\(branch)"])) != nil
            else {
                throw Failure.refused("Invalid branch name: “\(branch)”.")
            }
        }
        if let folderName {
            guard !folderName.isEmpty, folderName != ".", folderName != "..",
                !folderName.contains("/"), !folderName.contains("\\")
            else {
                throw Failure.refused("Invalid worktree folder name: “\(folderName)”.")
            }
        }
        let defaultName =
            name(repository.folder) + "-"
            + (branch.map { $0.replacing("/", with: "-") } ?? String(baseCommit.prefix(12)))
        let folder = try newFolder(at: nil, name: folderName ?? defaultName)
        try FileManager.default.removeItem(at: folder)
        do {
            let arguments =
                ["worktree", "add", "--quiet"]
                + (branch.map { ["-b", $0] } ?? ["--detach"])
                + [folder.path, baseCommit]
            _ = try await repository.runAsync(arguments)
            let createdHead = try await Git(folder.path).runAsync(["rev-parse", "--verify", "HEAD^{commit}"])
            guard createdHead == baseCommit else {
                throw Failure.refused("Worktree did not start at commit \(baseCommit.prefix(12)).")
            }
        } catch {
            _ = try? await repository.runAsync(["worktree", "remove", "--force", folder.path])
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return folder.path
    }

    // MARK: - Actions - Places

    private func newFolder(at place: String?, name: String? = nil) throws -> URL {
        let manager = FileManager.default
        if let place, place.contains("/"), !place.split(separator: "/").contains("..") {
            let folder = URL(filePath: home).appending(path: place)
            if !manager.fileExists(atPath: folder.path) {
                try manager.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
                try manager.createDirectory(at: folder, withIntermediateDirectories: false)
                if OhmWorkspaceService.validatedWorkspaceDirectory(folder.path, homeDirectory: URL(filePath: home))
                    != nil
                {
                    return folder
                }
                try manager.removeItem(at: folder)
            }
        }
        try manager.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let base = name ?? place.map(self.name) ?? "Folder"
        for attempt in 1... {
            let folder = elsewhere.appending(path: attempt == 1 ? base : "\(base)-\(attempt)")
            guard !manager.fileExists(atPath: folder.path) else { continue }
            try manager.createDirectory(at: folder, withIntermediateDirectories: false)
            return folder
        }
        throw Failure.refused("There is no room for the folder.")
    }

    private func repository(of checkout: MovedFolder.Checkout, among folders: [String]) -> Git? {
        let remote = checkout.remote.flatMap(WorkspaceFolderFacts.hosted)
        return folders.lazy.filter(OhmWorkspaceService.isDirectory).map { Git($0) }.first { git in
            if let remote {
                return (try? git("remote", "get-url", "origin")).flatMap(WorkspaceFolderFacts.hosted) == remote
            }
            return checkout.root.map { git.succeeds("cat-file", "-e", $0 + "^{commit}") } ?? false
        }.flatMap { try? Git($0("rev-parse", "--show-toplevel")) }
    }

    private func worktrees(of git: Git) throws -> [(folder: String, branch: String?)] {
        try git("worktree", "list", "--porcelain").components(separatedBy: "\n\n").compactMap { entry in
            let lines = entry.split(separator: "\n")
            guard let folder = lines.first(where: { $0.hasPrefix("worktree ") })?.dropFirst(9),
                OhmWorkspaceService.isDirectory(String(folder)), !lines.contains("bare")
            else { return nil }
            return (String(folder), lines.first { $0.hasPrefix("branch refs/heads/") }.map { String($0.dropFirst(18)) })
        }
    }

    private func place(_ folder: String) -> String {
        OhmWorkspaceService.isInside(folder, root: home) ? String(folder.dropFirst(home.count + 1)) : name(folder)
    }

    private func name(_ folder: String) -> String { (folder as NSString).lastPathComponent }

    // MARK: - Actions - Refusals

    private func refuseLarge(_ folder: String) throws {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey]
        var size = 0
        let files = FileManager.default.enumerator(at: URL(filePath: folder), includingPropertiesForKeys: Array(keys))
        while let file = files?.nextObject() as? URL {
            if Self.skippedPlainDirs.contains(file.lastPathComponent) {
                files?.skipDescendants()
                continue
            }
            size += (try? file.resourceValues(forKeys: keys))?.totalFileAllocatedSize ?? 0
            guard size <= Self.largestPlainFolder else {
                throw Failure.refused("“\(name(folder))” is larger than 2 GB. Choose a folder inside it.")
            }
        }
    }

    private func refuseChangedSubmodules(_ git: Git) throws {
        let status = try git("status", "--porcelain=v2", "--ignore-submodules=none", "--untracked-files=no")
        for line in status.split(separator: "\n") {
            let fields = line.split(separator: " ", maxSplits: 8)
            guard fields.count == 9, fields[2].hasPrefix("S"), fields[2].contains("M") || fields[2].contains("U")
            else { continue }
            throw Failure.refused("Commit and push the changes in the submodule “\(fields[8])” first.")
        }
    }

    private func refuseUnsentLargeFiles(_ git: Git, snapshot: String) throws {
        let changed = try git(
            "log", "-z", "--format=", "--name-only", "--diff-filter=d", snapshot, "--not", "--remotes")
        let paths = changed.split(whereSeparator: { $0 == "\0" || $0 == "\n" }).map(String.init)
        guard !paths.isEmpty else { return }
        let large = try git(["check-attr", "-z", "--stdin", "filter"], input: paths.joined(separator: "\0") + "\0")
            .split(separator: "\0")
        guard let index = large.firstIndex(of: "lfs"), index >= 2 else { return }
        throw Failure.refused("Push “\(large[index - 2])” first. Git LFS keeps its contents on the remote.")
    }

    private func secrets(_ git: Git) -> [String] {
        let ignored = (try? git("ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--directory")) ?? ""
        return ignored.split(separator: "\0").map(String.init).filter {
            OhmWorkspaceService.holdsSecrets($0) && !$0.contains("node_modules/")
        }
    }

    private func gitlinks(_ git: Git, in tree: String) throws -> [String] {
        try git("ls-tree", "-r", "-z", "--full-tree", tree).split(separator: "\0").filter { $0.hasPrefix("160000 ") }
            .compactMap { $0.split(separator: "\t").last.map(String.init) }
    }

    private static func ref(_ id: UUID, _ name: String) -> String { "refs/ohm/move/\(id)/\(name)" }
    private static func keptRef(_ branch: String?) -> String { "refs/ohm/moved/" + (branch ?? "detached") }
}

// MARK: - Git

/// Runs git in one folder without hooks, prompts, or interactive credentials.
struct Git {
    let folder: String
    private let environment: [String: String]

    init(_ folder: String, environment: [String: String] = [:]) {
        self.folder = folder
        self.environment = environment
    }

    @discardableResult
    func callAsFunction(_ arguments: String...) throws -> String { try self(arguments) }

    func succeeds(_ arguments: String...) -> Bool { (try? self(arguments)) != nil }

    func runAsync(_ arguments: [String], input: String? = nil) async throws -> String {
        let scratch = try makeScratch(input: input)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let process = try configuredProcess(arguments, scratch: scratch)
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch { continuation.resume(throwing: error) }
        }
        return try Self.finishOutput(arguments: arguments, status: status, scratch: scratch)
    }

    func callAsFunction(_ arguments: [String], input: String? = nil) throws -> String {
        let scratch = try makeScratch(input: input)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let process = try configuredProcess(arguments, scratch: scratch)
        try process.run()
        process.waitUntilExit()
        return try Self.finishOutput(arguments: arguments, status: process.terminationStatus, scratch: scratch)
    }

    /// Redirects stdio through temp files so large payloads never deadlock a pipe.
    private func makeScratch(input: String?) throws -> URL {
        let scratch = FileManager.default.temporaryDirectory.appending(path: "ohm-git-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        try Data((input ?? "").utf8).write(to: scratch.appending(path: "in"))
        for file in ["out", "err"] { try Data().write(to: scratch.appending(path: file)) }
        return scratch
    }

    private func configuredProcess(_ arguments: [String], scratch: URL) throws -> Process {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/git")
        process.arguments = ["-C", folder] + Self.settings.flatMap { ["-c", $0] } + arguments
        var values = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        values["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        values.merge(Self.environment) { $1 }
        values.merge(environment) { $1 }
        process.environment = values
        process.standardInput = try FileHandle(forReadingFrom: scratch.appending(path: "in"))
        process.standardOutput = try FileHandle(forWritingTo: scratch.appending(path: "out"))
        process.standardError = try FileHandle(forWritingTo: scratch.appending(path: "err"))
        return process
    }

    private static func finishOutput(arguments: [String], status: Int32, scratch: URL) throws -> String {
        guard status == 0 else {
            let said = (try? String(contentsOf: scratch.appending(path: "err"), encoding: .utf8)) ?? ""
            let reason = said.split(separator: "\n").last.map(String.init) ?? "It gave no reason."
            throw FolderMover.Failure.refused("Git couldn’t \(arguments.first ?? "run"). \(reason)")
        }
        let text = String(decoding: try Data(contentsOf: scratch.appending(path: "out")), as: UTF8.self)
        return text.hasSuffix("\n") ? String(text.dropLast()) : text
    }

    private static let settings = [
        "core.hooksPath=/dev/null", "core.fsmonitor=false", "submodule.recurse=false", "core.autocrlf=false",
        "commit.gpgSign=false", "gc.auto=0", "maintenance.auto=false",
    ]
    private static let environment = [
        "GIT_TERMINAL_PROMPT": "0", "GIT_ASKPASS": "", "SSH_ASKPASS": "", "GIT_LFS_SKIP_SMUDGE": "1",
        "GIT_SSH_COMMAND": "ssh -o BatchMode=yes -o ConnectTimeout=10",
        "GIT_AUTHOR_NAME": "Ohm", "GIT_AUTHOR_EMAIL": "ohm@localhost",
        "GIT_COMMITTER_NAME": "Ohm", "GIT_COMMITTER_EMAIL": "ohm@localhost",
    ]
}
