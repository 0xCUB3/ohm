import Foundation
import OhmCore
import Synchronization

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

    /// Every file of a checkout as it is now, without touching its index.
    private struct Snapshot {
        let commit: String
        let tree: String
        /// The tree of what is staged, whether or not it differs from the last commit.
        let index: String
        let staged: String?
        let inner: [String]
    }

    /// What one walk of a checkout tells of it.
    private struct Status {
        var branch: String?
        var isClean = true
        var changedSubmodule: String?
        /// Submodules with files of their own that no commit has, which don't come along.
        var untidySubmodules: [String] = []
        var ignored: [String] = []
    }

    /// Where a folder that came was put.
    private enum Landing {
        case new(URL)
        case worktree(Git, String)
        case reused(Checkpoint)
    }

    /// A checkout as it was before the work that came went into it.
    private struct Checkpoint {
        let git: Git
        let head: String
        /// A commit with every file as it was, which is `head` itself where nothing had changed.
        let snapshot: String
        let index: String

        var isClean: Bool { snapshot == head }
    }

    // MARK: - Static Variables

    private static let largestPlainFolder = 2 << 30
    private static let leftOut = ["node_modules/", ".venv/", ".build/", ".DS_Store", ".env", ".env.*"]
    private static let skippedPlainDirs: Set<String> = ["node_modules", ".venv", ".build"]
    private static let inProgressStates = [
        "MERGE_HEAD", "rebase-merge", "rebase-apply", "CHERRY_PICK_HEAD", "REVERT_HEAD",
    ]
    private static let mostLeftBehind = 50
    private static let mostCommitsTold = 64

    // MARK: - Variables

    private let home: String
    private let elsewhere: URL
    private var landing: Landing?
    private let queue = DispatchSerialQueue(label: "app.ohm.folder-mover", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    // MARK: - Initializers

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, elsewhere: URL) {
        self.home = OhmWorkspaceService.canonicalPath(home.path) ?? home.path
        self.elsewhere = elsewhere
    }

    // MARK: - Actions - Terms

    /// What `folder` is a checkout of, or nil for a folder without Git.
    public func offer(_ folder: String) async -> ChatMoveOffer.Repository? {
        guard let folder = OhmWorkspaceService.canonicalPath(folder), OhmWorkspaceService.isDirectory(folder),
            let (git, _, tip) = await checkout(folder, stopsWithTask: true)
        else { return nil }
        let remote = try? await git("remote", "get-url", "origin")
        return .init(
            place: place(git.folder), tip: tip, remote: remote, root: remote == nil ? try? await root(of: git) : nil)
    }

    /// What this Mac has of `repository` already.
    public func terms(for repository: ChatMoveOffer.Repository, checkouts: [String]) async -> ChatMoveTerms {
        guard Self.isCommit(repository.tip),
            let git = await self.repository(
                remote: repository.remote, root: repository.root, among: checkouts + [home + "/" + repository.place])
        else { return ChatMoveTerms() }
        let commits = try? await git(
            "for-each-ref", "--sort=-committerdate", "--count=\(Self.mostCommitsTold)", "--format=%(objectname)",
            "refs/heads", "refs/remotes")
        return ChatMoveTerms(
            hasRepository: true, hasTip: await git.hasCommit(repository.tip),
            commits: (commits ?? "").split(separator: "\n").map(String.init))
    }

    // MARK: - Actions - Packing

    /// Packs `folder` to `bundle`, unless the Mac that gave `terms` needs none. Without terms it may be one that knows
    /// only bundles with a snapshot. The terms tell of `offered`, which a commit made since has left behind. `isWhole` is
    /// for a Mac that turned out to lack what was left out before, whatever it said, and leaves out nothing.
    public func pack(
        _ folder: String, withWholeHistory isWhole: Bool, for terms: ChatMoveTerms? = nil, offered: String? = nil,
        id: UUID, to bundle: URL
    ) async throws -> MovedFolder {
        guard let folder = OhmWorkspaceService.canonicalPath(folder), OhmWorkspaceService.isDirectory(folder) else {
            throw Failure.refused("The chat’s folder is gone.")
        }
        guard let (git, directory, tip) = await checkout(folder, stopsWithTask: true) else {
            return try await packPlain(folder, id: id, to: bundle)
        }
        for state in Self.inProgressStates where FileManager.default.fileExists(atPath: directory + "/" + state) {
            throw Failure.refused("Finish or cancel the merge or rebase in “\(name(git.folder))” first.")
        }
        async let origin = try? git("remote", "get-url", "origin")
        let status = try await status(of: git)
        if let submodule = status.changedSubmodule {
            throw Failure.refused("Commit and push the changes in the submodule “\(submodule)” first.")
        }
        let remote = await origin
        let taken =
            if !status.isClean {
                try await snapshot(git, tip: tip, id: id)
            } else if terms != nil {
                Snapshot(commit: tip, tree: "", index: "", staged: nil, inner: [])
            } else {
                Snapshot(
                    commit: try await git("commit-tree", tip + "^{tree}", "-p", tip, "-m", "Moved by Ohm"), tree: "",
                    index: "", staged: nil, inner: [])
            }
        let unpushed =
            remote == nil ? tip : try await git("rev-list", "-n", "1", tip, "--not", "--remotes=origin")
        let isPushed = unpushed.isEmpty
        if !status.isClean || !isPushed { try await refuseUnsentLargeFiles(git, snapshot: taken.commit) }
        var moved = MovedFolder(
            place: place(git.folder), subfolder: String(folder.dropFirst(git.folder.count).drop { $0 == "/" }),
            snapshot: taken.commit,
            checkout: .init(
                branch: await ownName(of: status.branch, in: git), tip: tip, staged: taken.staged, remote: remote,
                root: remote == nil ? try await root(of: git) : nil, isPartial: true),
            leftBehind: Array(
                (secrets(among: status.ignored) + taken.inner + status.untidySubmodules).prefix(Self.mostLeftBehind)))
        let left = isWhole ? [] : await basis(of: git, offered: offered, hasRemote: remote != nil, terms)
        // Nothing is left to send when all of it is there or on the remote.
        if terms != nil, taken.commit == tip, !left.isEmpty,
            try await git(["rev-list", "-n", "1", tip, "--not"] + left).isEmpty
        {
            moved.hasBundle = false
            return moved
        }
        moved.checkout?.isPartial = !left.isEmpty
        try await write(
            [("snapshot", taken.commit)] + (taken.staged.map { [("staged", $0)] } ?? []), without: left, of: git,
            id: id, to: bundle)
        return moved
    }

    /// The commits a bundle leaves out, as `git rev-list` takes them after `--not`.
    private func basis(
        of git: Git, offered: String?, hasRemote: Bool, _ terms: ChatMoveTerms?
    ) async -> [String] {
        let remotes = hasRemote ? ["--remotes=origin"] : []
        guard let terms else { return remotes }
        if terms.hasTip, let offered { return [offered] }
        guard terms.hasRepository else { return [] }
        let told = terms.commits.prefix(Self.mostCommitsTold).filter(Self.isCommit)
        guard !told.isEmpty else { return remotes }
        let found = try? await git(
            ["cat-file", "--batch-check=%(objectname) %(objecttype)"], input: told.joined(separator: "\n") + "\n")
        return remotes
            + (found ?? "").split(separator: "\n").filter { $0.hasSuffix(" commit") }.map { String($0.dropLast(7)) }
    }

    private func write(
        _ commits: [(name: String, commit: String)], without left: [String], of git: Git, id: UUID, to bundle: URL
    ) async throws {
        // What is left of a move that was cancelled goes too.
        let keeper = Git(git.folder)
        do {
            try await git(
                ["update-ref", "--stdin"],
                input: commits.map { "update \(Self.ref(id, $0.name)) \($0.commit)\n" }.joined())
            try await git(
                ["bundle", "create", "--quiet", bundle.path] + commits.map { Self.ref(id, $0.name) }
                    + (left.isEmpty ? [] : ["--not"] + left))
        } catch {
            await forget(id, in: keeper)
            throw error
        }
        await forget(id, in: keeper)
    }

    private func packPlain(_ folder: String, id: UUID, to bundle: URL) async throws -> MovedFolder {
        try refuseLarge(folder)
        let scratch = bundle.deletingLastPathComponent().appending(path: "plain-\(id.uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await Git(folder)("init", "--quiet", "--bare", scratch.path)
        let git = Git(folder, environment: ["GIT_DIR": scratch.path, "GIT_WORK_TREE": folder], stopsWithTask: true)
        try Data(Self.leftOut.joined(separator: "\n").utf8).write(to: scratch.appending(path: "info/exclude"))
        try await git("add", "--all")
        let files = try await git("ls-files", "--stage")
        if let inner = files.split(separator: "\n").first(where: { $0.hasPrefix("160000 ") }) {
            let path = inner.split(separator: "\t").last.map(String.init) ?? ""
            throw Failure.refused("“\(name(folder))” holds other repositories, such as “\(path)”. Choose one of them.")
        }
        let commit = try await git("commit-tree", try await git("write-tree"), "-m", "Moved by Ohm")
        let ref = Self.ref(id, "snapshot")
        try await git("update-ref", ref, commit)
        try await git("bundle", "create", "--quiet", bundle.path, ref)
        let ignored = try? await git("ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--directory")
        return MovedFolder(
            place: place(folder), subfolder: "", snapshot: commit, checkout: nil,
            leftBehind: Array(
                secrets(among: (ignored ?? "").split(separator: "\0").map(String.init)).prefix(Self.mostLeftBehind)))
    }

    /// Every file as it is now. The ones in `known` count even where they are ignored.
    private func snapshot(_ git: Git, tip: String, id: UUID, knowing known: String? = nil) async throws -> Snapshot {
        let index = try await git("rev-parse", "--path-format=absolute", "--git-path", "index")
        let copy = index + "-ohm-" + id.uuidString
        defer { for file in [copy, copy + ".lock"] { try? FileManager.default.removeItem(atPath: file) } }
        if FileManager.default.fileExists(atPath: index) {
            try FileManager.default.copyItem(atPath: index, toPath: copy)
        }
        let own = git.with(["GIT_INDEX_FILE": copy])
        guard let stagedTree = try? await own("write-tree") else {
            try Task.checkCancellation()
            throw Failure.refused("Resolve the conflicts in “\(name(git.folder))” first.")
        }
        if let known { try await own("read-tree", known) }
        try await own("add", "--all", "--", ":/")
        var tree = try await own("write-tree")
        let inner = try await newRepositories(git, from: tip, to: tree)
        if !inner.isEmpty {
            for path in inner { try await own("rm", "--cached", "--quiet", "--", path) }
            tree = try await own("write-tree")
        }
        let staged =
            try await stagedTree == git("rev-parse", tip + "^{tree}")
            ? nil : own("commit-tree", stagedTree, "-p", tip, "-m", "Staged when Ohm moved the chat")
        return Snapshot(
            commit: try await own("commit-tree", tree, "-p", tip, "-m", "Moved by Ohm"), tree: tree,
            index: stagedTree, staged: staged, inner: inner)
    }

    /// The repositories inside that only `tree` has and that aren't submodules.
    private func newRepositories(_ git: Git, from tip: String, to tree: String) async throws -> [String] {
        let fields = try await git("diff-tree", "-r", "-z", "--no-renames", tip, tree).split(separator: "\0")
        let added = zip(fields, fields.dropFirst()).compactMap { change, path in
            change.hasPrefix(":") && !change.hasPrefix(":160000") && change.dropFirst(8).hasPrefix("160000")
                ? String(path) : nil
        }
        guard !added.isEmpty else { return [] }
        let modules = try? await git("config", "--file", git.folder + "/.gitmodules", "--get-regexp", #"\.path$"#)
        let known = (modules ?? "").split(separator: "\n").map { String($0.drop { $0 != " " }.dropFirst()) }
        return added.filter { !known.contains($0) }
    }

    // MARK: - Actions - Unpacking

    /// Restores `bundle` on disk and returns the folder path where the chat should continue. It runs to its end even in
    /// a cancelled task, so no checkout is left half written.
    public func unpack(
        _ moved: MovedFolder, id: UUID, from bundle: URL, checkouts: [String],
        isBusy: @Sendable (String) async -> Bool = { _ in false }
    ) async throws -> String {
        guard
            ([moved.snapshot, moved.checkout?.tip, moved.checkout?.staged].compactMap(\.self)).allSatisfy(Self.isCommit)
        else { throw Failure.refused("The folder didn’t arrive as it was sent.") }
        guard let checkout = moved.checkout else {
            return try await populateNewFolder(moved, id: id, bundle: bundle) { git, folder in
                try await git("reset", "--quiet", "--hard", moved.snapshot)
                try FileManager.default.removeItem(at: folder.appending(path: ".git"))
            }
        }
        let top: String
        if let repository = await repository(
            remote: checkout.remote, root: checkout.root, among: checkouts + [home + "/" + moved.place])
        {
            top = try await place(moved, checkout, id: id, bundle: bundle, in: repository, isBusy: isBusy)
        } else {
            guard !checkout.isPartial, moved.hasBundle != false else { throw Failure.needsWholeHistory }
            top = try await populateNewFolder(moved, id: id, bundle: bundle) { git, _ in
                if let remote = checkout.remote { try await git("remote", "add", "origin", remote) }
                if let branch = checkout.branch {
                    try await git("symbolic-ref", "HEAD", "refs/heads/" + branch)
                    try await git("update-ref", "refs/heads/" + branch, checkout.tip)
                } else {
                    try await git("update-ref", "--no-deref", "HEAD", checkout.tip)
                }
                try await self.fill(git, with: moved.snapshot, on: checkout.tip, staged: checkout.staged)
                await self.forget(id, in: git)
            }
        }
        return moved.subfolder.isEmpty ? top : top + "/" + moved.subfolder
    }

    private func populateNewFolder(
        _ moved: MovedFolder, id: UUID, bundle: URL, _ body: (Git, URL) async throws -> Void
    ) async throws -> String {
        let folder = try newFolder(at: moved.place)
        do {
            let git = Git(folder.path)
            try await git("init", "--quiet")
            try await fetch(id, from: bundle, into: git)
            try await refuseOther(than: moved, id: id, in: git)
            try await body(git, folder)
            landing = .new(folder)
            return folder.path
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    private func place(
        _ moved: MovedFolder, _ checkout: MovedFolder.Checkout, id: UUID, bundle: URL, in repository: Git,
        isBusy: @Sendable (String) async -> Bool
    ) async throws -> String {
        do {
            try await bring(moved, checkout, id: id, bundle: bundle, into: repository)
            let folder = try await settle(moved, checkout, in: repository, isBusy: isBusy)
            await forget(id, in: repository)
            return folder
        } catch {
            await forget(id, in: repository)
            throw error
        }
    }

    /// Gets the commits that `moved` names into `repository`, from the bundle and, for what it leaves out, the remote.
    private func bring(
        _ moved: MovedFolder, _ checkout: MovedFolder.Checkout, id: UUID, bundle: URL, into repository: Git
    ) async throws {
        func arrives() async -> Bool {
            if moved.hasBundle == false { return await repository.hasCommit(checkout.tip) }
            return (try? await fetch(id, from: bundle, into: repository)) != nil
        }
        if await !arrives() {
            _ = try? await repository("fetch", "--quiet", "--no-recurse-submodules", "origin")
            guard await arrives() else {
                throw checkout.isPartial
                    ? Failure.needsWholeHistory : Failure.refused("The folder didn’t arrive whole.")
            }
        }
        if moved.hasBundle == false {
            guard moved.snapshot == checkout.tip, checkout.staged == nil else {
                throw Failure.refused("The folder didn’t arrive as it was sent.")
            }
        } else {
            try await refuseOther(than: moved, id: id, in: repository)
        }
    }

    /// Puts the work into the checkout it belongs in where nothing is lost by it, or else into a worktree of its own.
    private func settle(
        _ moved: MovedFolder, _ checkout: MovedFolder.Checkout, in repository: Git,
        isBusy: @Sendable (String) async -> Bool
    ) async throws -> String {
        let worktrees = try await worktrees(of: repository)
        for own in worktrees where own.branch == checkout.branch {
            let git = Git(own.folder)
            guard await !isBusy(own.folder), let before = try await takes(git, moved, checkout) else { continue }
            if before.isClean, before.head == moved.snapshot { return own.folder }
            do {
                if !before.isClean { try await git("add", "--all", "--", ":/") }
                try await fill(git, with: moved.snapshot, on: checkout.tip, staged: checkout.staged)
            } catch {
                try? await restore(before, from: moved)
                throw error
            }
            landing = .reused(before)
            return own.folder
        }
        let branch: String? =
            if let wanted = checkout.branch {
                try await freeBranch(wanted, tip: checkout.tip, repository, worktrees)
            } else { nil }
        let folder = try newFolder(
            at: nil, name: name(repository.folder) + (branch.map { "-" + $0.replacing("/", with: "-") } ?? ""))
        try FileManager.default.removeItem(at: folder)
        do {
            try await repository(
                ["worktree", "add", "--quiet", "--no-checkout"]
                    + (branch.map { ["-B", $0] } ?? ["--detach"]) + [folder.path, checkout.tip])
            try await fill(Git(folder.path), with: moved.snapshot, on: checkout.tip, staged: checkout.staged)
            if let branch, let wanted = checkout.branch, branch != wanted {
                try await repository("config", Self.ownNameKey(branch), wanted)
            }
            landing = .worktree(repository, folder.path)
        } catch {
            _ = try? await repository("worktree", "remove", "--force", folder.path)
            throw error
        }
        return folder.path
    }

    /// How the checkout is now, when it can become what `moved` is without losing anything. It can when it has no work of
    /// its own, or only what left it with a chat.
    private func takes(
        _ git: Git, _ moved: MovedFolder, _ checkout: MovedFolder.Checkout
    ) async throws -> Checkpoint? {
        let head = try await git("rev-parse", "HEAD")
        guard await git.succeeds("merge-base", "--is-ancestor", head, checkout.tip),
            let status = try? await status(of: git), status.changedSubmodule == nil
        else { return nil }
        let kept = Self.keptRef(checkout.branch)
        let before: Checkpoint
        if status.isClean {
            // Any commit may be checked out without a branch, so only the one a chat left from is known to be free.
            if checkout.branch == nil {
                let left = try? await git("rev-list", "--parents", "-n", "1", kept)
                guard left?.split(separator: " ").contains(Substring(head)) == true else { return nil }
            }
            before = Checkpoint(git: git, head: head, snapshot: head, index: head)
        } else {
            // What is staged may be nowhere else, even where the files are as they were.
            guard let snapshot = try? await snapshot(git, tip: head, id: UUID()),
                let left = try? await git(
                    "rev-parse", kept + "^{tree}", Self.keptIndexRef(checkout.branch) + "^{tree}"),
                left == snapshot.tree + "\n" + snapshot.index
            else { return nil }
            before = Checkpoint(git: git, head: head, snapshot: snapshot.commit, index: snapshot.index)
        }
        if before.snapshot == moved.snapshot { return before }
        // What is ignored here isn't in the way unless the work that came has a file in its place.
        let added = try await git(
            "diff-tree", "-r", "-z", "--no-renames", "--diff-filter=A", "--name-only", before.snapshot,
            moved.snapshot)
        let isBlocked = added.split(separator: "\0").contains { isTaken(String($0), in: git.folder) }
        return isBlocked ? nil : before
    }

    /// Whether anything is where the new file `path` goes, or a file where one of its folders does.
    private func isTaken(_ path: String, in folder: String) -> Bool {
        var place = folder
        let parts = path.split(separator: "/")
        for (index, part) in parts.enumerated() {
            place += "/" + part
            var info = stat()
            guard lstat(place, &info) == 0 else { return false }
            if index == parts.count - 1 || info.st_mode & S_IFMT != S_IFDIR { return true }
        }
        return false
    }

    private func freeBranch(
        _ branch: String, tip: String, _ repository: Git, _ worktrees: [(folder: String, branch: String?)]
    ) async throws -> String {
        for attempt in 0... {
            let name = attempt == 0 ? branch : "\(branch)-moved" + (attempt == 1 ? "" : "-\(attempt)")
            guard !worktrees.contains(where: { $0.branch == name }) else { continue }
            guard let own = try? await repository("rev-parse", "--verify", "--quiet", "refs/heads/" + name) else {
                return name
            }
            if await repository.succeeds("merge-base", "--is-ancestor", own, tip) { return name }
        }
        return branch
    }

    /// Makes the checkout have the files of `snapshot` on top of `tip`, with `staged` in its index.
    private func fill(_ git: Git, with snapshot: String, on tip: String, staged: String?) async throws {
        try await git("reset", "--quiet", "--hard", snapshot)
        if snapshot != tip {
            try await git("reset", "--quiet", "--mixed", tip)
            if let staged { try await git("read-tree", staged) }
            _ = try? await git("update-index", "-q", "--refresh")
        }
        if FileManager.default.fileExists(atPath: git.folder + "/.gitmodules") {
            _ = try? await git("submodule", "update", "--quiet", "--init", "--recursive")
        }
        if await usesLargeFiles(git) { _ = try? await git("lfs", "pull") }
    }

    private func forget(_ id: UUID, in git: Git) async {
        let refs = ["snapshot", "staged"].map { "delete \(Self.ref(id, $0))\n" }
        _ = try? await git(["update-ref", "--stdin"], input: refs.joined())
    }

    private func fetch(_ id: UUID, from bundle: URL, into git: Git) async throws {
        try await git(
            "fetch", "--quiet", "--no-tags", "--no-recurse-submodules", bundle.path,
            "+refs/ohm/move/\(id)/*:refs/ohm/move/\(id)/*")
    }

    /// The bundle has what `moved` says it has, each on top of the last commit.
    private func refuseOther(than moved: MovedFolder, id: UUID, in git: Git) async throws {
        for (name, commit) in [("snapshot", Optional(moved.snapshot)), ("staged", moved.checkout?.staged)] {
            guard let commit else { continue }
            let line = try await git("rev-list", "--parents", "-n", "1", Self.ref(id, name)).split(separator: " ")
            let isOwn = line.first.map(String.init) == moved.checkout?.tip
            guard line.first.map(String.init) == commit,
                isOwn || line.dropFirst().map(String.init) == (moved.checkout.map { [$0.tip] } ?? [])
            else { throw Failure.refused("The folder didn’t arrive as it was sent.") }
        }
    }

    // MARK: - Actions - After

    /// Notes that what is in `folder` now, its files and what is staged, is also on the other Mac.
    public func keep(_ moved: MovedFolder, in folder: String) async {
        guard let checkout = moved.checkout else { return }
        _ = try? await Git(folder)(
            ["update-ref", "--stdin"],
            input: """
                update \(Self.keptRef(checkout.branch)) \(moved.snapshot)
                update \(Self.keptIndexRef(checkout.branch)) \(checkout.staged ?? checkout.tip)

                """)
    }

    /// Takes back what `unpack` put on this Mac, for a chat that couldn't be kept here. The Mac it came from has it all.
    public func undo(_ moved: MovedFolder) async {
        switch landing {
        case .new(let folder): try? FileManager.default.removeItem(at: folder)
        case .worktree(let repository, let folder):
            _ = try? await repository("worktree", "remove", "--force", folder)
        case .reused(let before):
            // Whoever changed anything since would lose it.
            if await isAsItCame(before, moved) { try? await restore(before, from: moved) }
        case nil: break
        }
        landing = nil
    }

    /// Puts the checkout back to how it was before `moved`, or as much of it as got there, went into it.
    private func restore(_ before: Checkpoint, from moved: MovedFolder) async throws {
        // Git removes only files it knows of, which the ones that came are once the index has them.
        try await before.git("read-tree", moved.snapshot)
        try await fill(before.git, with: before.snapshot, on: before.head, staged: before.index)
    }

    /// Whether the checkout that was `before` is all as `moved` made it: its commit, what is staged, and every file, with
    /// none added, changed or brought back since.
    private func isAsItCame(_ before: Checkpoint, _ moved: MovedFolder) async -> Bool {
        let git = before.git
        guard let checkout = moved.checkout,
            let said = try? await git(
                "rev-parse", "HEAD", moved.snapshot + "^{tree}", (checkout.staged ?? checkout.tip) + "^{tree}"),
            (try? await git("symbolic-ref", "--quiet", "--short", "HEAD")) == checkout.branch,
            let now = try? await snapshot(git, tip: checkout.tip, id: UUID(), knowing: moved.snapshot),
            said == [checkout.tip, now.tree, now.index].joined(separator: "\n"),
            let removed = try? await git(
                "diff-tree", "-r", "-z", "--no-renames", "--diff-filter=D", "--name-only", before.snapshot,
                moved.snapshot)
        else { return false }
        // One that came back and is ignored now goes unseen above, and would still be written over.
        return !removed.split(separator: "\0").contains { isTaken(String($0), in: git.folder) }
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
        guard GitName.isCommitSHA(baseCommit) else {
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
            guard GitName.isSafeRef(branch), branch != "HEAD",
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

    /// The checkout `folder` is in, its Git directory and its last commit. Nil for a folder that no commit has.
    private func checkout(_ folder: String, stopsWithTask: Bool) async -> (git: Git, directory: String, tip: String)? {
        let git = Git(folder, stopsWithTask: stopsWithTask)
        guard let said = try? await git("rev-parse", "--show-toplevel", "--absolute-git-dir", "HEAD"),
            case let lines = said.split(separator: "\n").map(String.init), lines.count == 3, Self.isCommit(lines[2])
        else { return nil }
        if lines[0] != folder, await git.succeeds("check-ignore", "-q", folder) { return nil }
        return (Git(lines[0], stopsWithTask: stopsWithTask), lines[1], lines[2])
    }

    private func status(of git: Git) async throws -> Status {
        let said = try await git(
            "status", "--porcelain=v2", "-z", "--branch", "--no-renames", "--untracked-files=normal",
            "--ignored=matching", "--ignore-submodules=none")
        var status = Status()
        for line in said.split(separator: "\0") {
            let rest = String(line.dropFirst(2))
            switch line.first {
            case "#":
                if let head = line.wholeMatch(of: /# branch\.head (.+)/)?.1, head != "(detached)" {
                    status.branch = String(head)
                }
            case "!": status.ignored.append(rest)
            case "1":
                let fields = line.split(separator: " ", maxSplits: 8)
                if fields.count == 9, fields[2].hasPrefix("S") {
                    if fields[2].contains("M") { status.changedSubmodule = String(fields[8]) }
                    if fields[2] == "S..U", fields[1] == ".M" {
                        status.untidySubmodules.append(String(fields[8]))
                        continue
                    }
                }
                status.isClean = false
            default: status.isClean = false
            }
        }
        return status
    }

    /// The first commit of all, which every clone shares.
    private func root(of git: Git) async throws -> String? {
        try await git("rev-list", "--max-parents=0", "HEAD").split(separator: "\n").last.map(String.init)
    }

    private func repository(remote: String?, root: String?, among folders: [String]) async -> Git? {
        let hosted = remote.flatMap(WorkspaceFolderFacts.hosted)
        for folder in folders where OhmWorkspaceService.isDirectory(folder) {
            let git = Git(folder)
            let isSame =
                if let hosted {
                    (try? await git("remote", "get-url", "origin")).flatMap(WorkspaceFolderFacts.hosted) == hosted
                } else if let root, Self.isCommit(root) { await git.hasCommit(root) } else { false }
            if isSame, let top = try? await git("rev-parse", "--show-toplevel") { return Git(top) }
        }
        return nil
    }

    private func worktrees(of git: Git) async throws -> [(folder: String, branch: String?)] {
        try await git("worktree", "list", "--porcelain").components(separatedBy: "\n\n").compactMap { entry in
            let lines = entry.split(separator: "\n")
            guard let folder = lines.first(where: { $0.hasPrefix("worktree ") })?.dropFirst(9),
                OhmWorkspaceService.isDirectory(String(folder)), !lines.contains("bare")
            else { return nil }
            return (String(folder), lines.first { $0.hasPrefix("branch refs/heads/") }.map { String($0.dropFirst(18)) })
        }
    }

    /// What `branch` was called on the Mac it came from, where that name was taken here, so it goes home as itself. One
    /// that was pushed since goes by the name it has there.
    private func ownName(of branch: String?, in git: Git) async -> String? {
        guard let branch, branch.contains("-moved"),
            let name = try? await git("config", "--get", Self.ownNameKey(branch)), !name.isEmpty,
            await !git.succeeds("config", "--get", "branch.\(branch).merge")
        else { return branch }
        return name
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

    private func refuseUnsentLargeFiles(_ git: Git, snapshot: String) async throws {
        guard await usesLargeFiles(git, in: snapshot) else { return }
        let changed = try await git(
            "log", "-z", "--format=", "--name-only", "--diff-filter=d", snapshot, "--not", "--remotes")
        let paths = changed.split(whereSeparator: { $0 == "\0" || $0 == "\n" }).map(String.init)
        guard !paths.isEmpty else { return }
        let large = try await git(
            ["check-attr", "-z", "--stdin", "filter"], input: paths.joined(separator: "\0") + "\0"
        ).split(separator: "\0")
        guard let index = large.firstIndex(of: "lfs"), index >= 2 else { return }
        throw Failure.refused("Push “\(large[index - 2])” first. Git LFS keeps its contents on the remote.")
    }

    /// Whether a `.gitattributes` of `tree`, or of what is checked out, gives any file to Git LFS.
    private func usesLargeFiles(_ git: Git, in tree: String? = nil) async -> Bool {
        (try? await git(
            ["grep", "--quiet", "--fixed-strings", "-e", "filter=lfs", tree ?? "--cached", "--"]
                + [":(top,glob)**/.gitattributes"])) != nil
    }

    private func secrets(among ignored: [String]) -> [String] {
        ignored.filter { OhmWorkspaceService.holdsSecrets($0) && !$0.contains("node_modules/") }
    }

    private static func isCommit(_ text: String) -> Bool {
        [40, 64].contains(text.utf8.count) && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func ref(_ id: UUID, _ name: String) -> String { "refs/ohm/move/\(id)/\(name)" }
    private static func keptRef(_ branch: String?) -> String { "refs/ohm/moved/" + (branch ?? "detached") }
    private static func keptIndexRef(_ branch: String?) -> String { "refs/ohm/moved-index/" + (branch ?? "detached") }
    private static func ownNameKey(_ branch: String) -> String { "branch.\(branch).ohmMovedFrom" }
}

// MARK: - Git

/// Runs git in one folder without hooks, prompts, or interactive credentials.
struct Git: Sendable {
    /// A process that a cancelled task may end at any time, even before it began.
    private final class Run: Sendable {
        private let state = Mutex<(process: Process?, isCancelled: Bool)>((nil, false))

        func start(_ process: sending Process) throws {
            try state.withLock { state in
                guard !state.isCancelled else { throw CancellationError() }
                try process.run()
                state.process = process
            }
        }

        func cancel() {
            state.withLock { state in
                state.isCancelled = true
                state.process?.terminate()
            }
        }
    }

    /// Git itself, which `/usr/bin/git` takes longer to look for than most commands take to run.
    private static let found = Task {
        let git = Git("/")
        let place = try? await git.run(Self.standard, ["--exec-path"])
        return place.map { $0 + "/git" } ?? Self.standard
    }
    private static let standard = "/usr/bin/git"

    let folder: String
    private let environment: [String: String]
    /// Whether git ends with the task that runs it, which only what changes nothing may do.
    private let stopsWithTask: Bool

    init(_ folder: String, environment: [String: String] = [:], stopsWithTask: Bool = false) {
        self.folder = folder
        self.environment = environment
        self.stopsWithTask = stopsWithTask
    }

    func with(_ environment: [String: String]) -> Git {
        Git(folder, environment: self.environment.merging(environment) { $1 }, stopsWithTask: stopsWithTask)
    }

    @discardableResult
    func callAsFunction(_ arguments: String...) async throws -> String { try await runAsync(arguments) }

    @discardableResult
    func callAsFunction(_ arguments: [String], input: String? = nil) async throws -> String {
        try await runAsync(arguments, input: input)
    }

    func succeeds(_ arguments: String...) async -> Bool { (try? await runAsync(arguments)) != nil }

    func hasCommit(_ commit: String) async -> Bool { await succeeds("cat-file", "-e", commit + "^{commit}") }

    func runAsync(_ arguments: [String], input: String? = nil) async throws -> String {
        let program = await Self.found.value
        // Xcode may have been moved since.
        let isThere = FileManager.default.isExecutableFile(atPath: program)
        return try await run(isThere ? program : Self.standard, arguments, input: input)
    }

    private func run(_ program: String, _ arguments: [String], input: String? = nil) async throws -> String {
        let scratch = try makeScratch(input: input)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let run = Run()
        let status: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                do {
                    let process = try configuredProcess(program, arguments, scratch: scratch)
                    process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
                    try run.start(process)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            if stopsWithTask { run.cancel() }
        }
        if stopsWithTask { try Task.checkCancellation() }
        return try Self.finishOutput(arguments: arguments, status: status, scratch: scratch)
    }

    /// Redirects stdio through temp files so large payloads never deadlock a pipe.
    private func makeScratch(input: String?) throws -> URL {
        let scratch = FileManager.default.temporaryDirectory.appending(path: "ohm-git-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        try Data((input ?? "").utf8).write(to: scratch.appending(path: "in"))
        for file in ["out", "err"] { try Data().write(to: scratch.appending(path: file)) }
        return scratch
    }

    private func configuredProcess(_ program: String, _ arguments: [String], scratch: URL) throws -> Process {
        let process = Process()
        process.executableURL = URL(filePath: program)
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
