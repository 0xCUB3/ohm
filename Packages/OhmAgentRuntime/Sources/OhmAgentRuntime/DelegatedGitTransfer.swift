import Foundation
import OhmCore

/// Pure-Git commit inspection and incremental bundle transfer for multi-Mac delegation.
///
/// Reuses `FolderMover`'s hardened `/usr/bin/git` runner (no hooks, no prompts, strict argument arrays)
/// and never modifies the primary checkout's working tree, index, or checked-out branch.
public enum DelegatedGitTransfer {
    // MARK: - Types

    public enum Failure: Error, Equatable, LocalizedError, Sendable {
        case invalidCommitSHA(String)
        case invalidRefName(String)
        case notARepository(String)
        case repositoryOutsideWorkspace(String)
        case commitNotFound(String)
        case emptyBundle
        case bundleTooLarge(actualBytes: Int, maxBytes: Int)
        case bundleVerificationFailed(String)
        case headMismatch(expected: String)

        public var errorDescription: String? {
            switch self {
            case .invalidCommitSHA(let sha): "Invalid commit SHA: “\(sha)”."
            case .invalidRefName(let ref): "Invalid Git ref name: “\(ref)”."
            case .notARepository(let path): "“\(path)” is not inside a Git repository."
            case .repositoryOutsideWorkspace(let path):
                "“\(path)” is a subfolder of a Git repository; authorize the repository root instead."
            case .commitNotFound(let sha): "Commit \(sha.prefix(12)) is not available in this repository."
            case .emptyBundle: "The Git bundle is empty."
            case .bundleTooLarge(let actualBytes, let maxBytes):
                "The Git bundle is \(actualBytes) bytes, exceeding the \(maxBytes)-byte limit."
            case .bundleVerificationFailed(let reason): "The Git bundle could not be verified. \(reason)"
            case .headMismatch(let expected):
                "The Git bundle does not contain expected commit \(expected.prefix(12))."
            }
        }
    }

    // MARK: - Static Variables

    public static let defaultMaxBundleBytes = 16 * 1024 * 1024
    private static let exportRefPrefix = "refs/ohm/export/"

    // MARK: - Actions - Inspection

    /// Returns the canonical Git top-level root containing `path`, or nil when `path` is not in a Git repository.
    public static func gitTopLevel(of path: String) async -> String? {
        guard OhmWorkspaceService.isDirectory(path) else { return nil }
        let canonical = AgentWorktreeManager.canonicalPath(path)
        guard let topLevel = try? await Git(canonical).runAsync(["rev-parse", "--show-toplevel"]) else { return nil }
        return AgentWorktreeManager.canonicalPath(topLevel)
    }

    /// Returns the exact 40-character lowercase hex SHA of `HEAD`, ignoring dirty working tree state.
    public static func headCommit(in repoPath: String) async throws -> String {
        let git = try await repositoryGit(for: repoPath)
        let sha: String
        do {
            sha = try await git.runAsync(["rev-parse", "--verify", "HEAD^{commit}"])
        } catch {
            throw Failure.commitNotFound("HEAD")
        }
        guard GitName.isCommitSHA(sha) else { throw Failure.invalidCommitSHA(sha) }
        return sha
    }

    /// Returns true when `sha` is a valid commit SHA and exists as a commit object in `repoPath`.
    public static func hasCommit(_ sha: String, in repoPath: String) async -> Bool {
        guard GitName.isCommitSHA(sha), let git = try? await repositoryGit(for: repoPath) else { return false }
        return (try? await git.runAsync(["cat-file", "-e", "\(sha)^{commit}"])) != nil
    }

    /// The newest `limit` commits of any branch, which another Mac needn't send again.
    public static func recentCommits(_ limit: Int, in repoPath: String) async -> [String] {
        guard let git = try? await repositoryGit(for: repoPath),
            let output = try? await git.runAsync(["rev-list", "--max-count=\(limit)", "--all"])
        else { return [] }
        return output.split(whereSeparator: \.isNewline).map(String.init).filter(GitName.isCommitSHA)
    }

    /// Fetches `origin` without touching the primary working tree or current branch, then re-checks `hasCommit`.
    public static func fetchCommitFromOrigin(_ sha: String, in repoPath: String) async -> Bool {
        guard GitName.isCommitSHA(sha), let git = try? await repositoryGit(for: repoPath) else { return false }
        if await hasCommit(sha, in: repoPath) { return true }
        _ = try? await git.runAsync(["fetch", "--quiet", "--no-tags", "--no-recurse-submodules", "origin"])
        if await hasCommit(sha, in: repoPath) { return true }
        _ = try? await git.runAsync(["fetch", "--quiet", "--no-tags", "--no-recurse-submodules", "origin", sha])
        return await hasCommit(sha, in: repoPath)
    }

    /// Returns `git diff --shortstat` between two exact commit SHAs, or nil if invalid or identical.
    public static func diffStat(base: String, head: String, in repoPath: String) async -> String? {
        guard GitName.isCommitSHA(base), GitName.isCommitSHA(head),
            let git = try? await repositoryGit(for: repoPath),
            let output = try? await git.runAsync([
                "diff", "--shortstat", "--no-ext-diff", "--no-color", "\(base)..\(head)",
            ])
        else { return nil }
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Returns true when `repoPath` has staged, unstaged, or untracked changes.
    public static func hasUncommittedChanges(in repoPath: String) async -> Bool {
        guard let git = try? await repositoryGit(for: repoPath),
            let output = try? await git.runAsync(["status", "--porcelain"])
        else { return false }
        return !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - Actions - Bundles

    /// Exports an incremental Git bundle containing `head` and objects missing from `knownCommits`.
    /// Returns empty `Data` when `head` is already included in `knownCommits` or is an ancestor of one.
    public static func exportIncrementalBundle(
        head: String,
        excluding knownCommits: [String],
        in repoPath: String,
        maxBytes: Int = defaultMaxBundleBytes
    ) async throws -> Data {
        guard GitName.isCommitSHA(head) else { throw Failure.invalidCommitSHA(head) }
        guard maxBytes >= 0 else { throw Failure.bundleTooLarge(actualBytes: 0, maxBytes: maxBytes) }
        let git = try await repositoryGit(for: repoPath)
        guard (try? await git.runAsync(["cat-file", "-e", "\(head)^{commit}"])) != nil else {
            throw Failure.commitNotFound(head)
        }

        var uniqueKnown: [String] = []
        var seenKnown = Set<String>()
        for known in knownCommits {
            guard GitName.isCommitSHA(known) else { throw Failure.invalidCommitSHA(known) }
            if known == head { return Data() }
            if seenKnown.insert(known).inserted { uniqueKnown.append(known) }
        }

        var exclusions: [String] = []
        for known in uniqueKnown {
            guard (try? await git.runAsync(["cat-file", "-e", "\(known)^{commit}"])) != nil else { continue }
            if (try? await git.runAsync(["merge-base", "--is-ancestor", head, known])) != nil {
                return Data()
            }
            exclusions.append("^\(known)")
        }

        let tempRef = exportRefPrefix + UUID().uuidString.lowercased()
        let scratch = FileManager.default.temporaryDirectory
            .appending(path: "ohm-export-\(UUID().uuidString.lowercased())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let bundleFile = scratch.appending(path: "transfer.bundle")
        _ = try await git.runAsync(["update-ref", tempRef, head])
        do {
            _ = try await git.runAsync(["bundle", "create", "--quiet", bundleFile.path, tempRef] + exclusions)
            let size = (try bundleFile.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size <= maxBytes else {
                throw Failure.bundleTooLarge(actualBytes: size, maxBytes: maxBytes)
            }
            let data = try Data(contentsOf: bundleFile)
            _ = try? await git.runAsync(["update-ref", "-d", tempRef])
            return data
        } catch {
            _ = try? await git.runAsync(["update-ref", "-d", tempRef])
            throw error
        }
    }

    /// Verifies `data` and fetches `expectedHead` into the namespaced ref `refName` (under `refs/ohm/`).
    /// Never modifies the primary working tree, index, or checked-out branch.
    @discardableResult
    public static func importBundle(
        _ data: Data,
        expectedHead: String,
        intoRef refName: String,
        in repoPath: String
    ) async throws -> String {
        guard GitName.isCommitSHA(expectedHead) else { throw Failure.invalidCommitSHA(expectedHead) }
        guard GitName.isOhmRef(refName) else { throw Failure.invalidRefName(refName) }
        guard !data.isEmpty else { throw Failure.emptyBundle }

        let git = try await repositoryGit(for: repoPath)
        guard (try? await git.runAsync(["check-ref-format", refName])) != nil else {
            throw Failure.invalidRefName(refName)
        }

        let scratch = FileManager.default.temporaryDirectory
            .appending(path: "ohm-import-\(UUID().uuidString.lowercased())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let bundleFile = scratch.appending(path: "transfer.bundle")
        try data.write(to: bundleFile, options: .atomic)

        do {
            _ = try await git.runAsync(["bundle", "verify", "--quiet", bundleFile.path])
        } catch {
            throw Failure.bundleVerificationFailed(error.localizedDescription)
        }

        let headsOutput: String
        do {
            headsOutput = try await git.runAsync(["bundle", "list-heads", bundleFile.path])
        } catch {
            throw Failure.bundleVerificationFailed(error.localizedDescription)
        }

        guard let bundleRef = matchingBundleRef(in: headsOutput, for: expectedHead) else {
            throw Failure.headMismatch(expected: expectedHead)
        }

        try Task.checkCancellation()
        _ = try await git.runAsync([
            "fetch", "--quiet", "--no-tags", "--no-recurse-submodules", bundleFile.path,
            "+\(bundleRef):\(refName)",
        ])

        guard let resolved = try? await git.runAsync(["rev-parse", "--verify", "--quiet", "\(refName)^{commit}"]),
            resolved == expectedHead,
            (try? await git.runAsync(["cat-file", "-e", "\(expectedHead)^{commit}"])) != nil
        else {
            throw Failure.headMismatch(expected: expectedHead)
        }
        return resolved
    }

    // MARK: - Actions - Reading

    private static func matchingBundleRef(in headsOutput: String, for expectedHead: String) -> String? {
        for line in headsOutput.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard fields.count == 2 else { continue }
            let sha = String(fields[0])
            let ref = String(fields[1])
            guard sha == expectedHead else { continue }
            if ref == "HEAD" || (ref.hasPrefix("refs/") && GitName.isSafeRef(ref)) {
                return ref
            }
        }
        return nil
    }

    private static func repositoryGit(for repoPath: String) async throws -> Git {
        guard OhmWorkspaceService.isDirectory(repoPath) else {
            throw Failure.notARepository(repoPath)
        }
        let canonicalRepo = AgentWorktreeManager.canonicalPath(repoPath)
        let git = Git(canonicalRepo)
        let topLevel: String
        do {
            topLevel = try await git.runAsync(["rev-parse", "--show-toplevel"])
        } catch {
            throw Failure.notARepository(repoPath)
        }
        let canonicalTopLevel = AgentWorktreeManager.canonicalPath(topLevel)
        guard AgentWorktreeManager.isInsideOrEqual(canonicalTopLevel, root: canonicalRepo) else {
            throw Failure.repositoryOutsideWorkspace(repoPath)
        }
        return Git(canonicalTopLevel)
    }
}
