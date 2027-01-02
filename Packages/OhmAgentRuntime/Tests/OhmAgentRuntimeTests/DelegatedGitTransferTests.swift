import Foundation
import OhmCore
import Testing

@testable import OhmAgentRuntime

private struct TwoRepos {
    let root: URL
    let remote: URL
    let source: URL
    let target: URL

    init() throws {
        root = URL(filePath: OhmWorkspaceService.canonicalPath("/tmp")!)
            .appending(path: "ohm-git-xfer-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        remote = root.appending(path: "remote.git", directoryHint: .isDirectory)
        source = root.appending(path: "source", directoryHint: .isDirectory)
        target = root.appending(path: "target", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func setupSharedBase() async throws -> String {
        _ = try await Git(root.path)("init", "--quiet", "--bare", "-b", "main", remote.path)
        _ = try await Git(root.path)("clone", "--quiet", remote.path, source.path)
        try write("base\n", to: "README.md", in: source)
        _ = try await Git(source.path)("add", "README.md")
        _ = try await Git(source.path)("commit", "--quiet", "-m", "base")
        _ = try await Git(source.path)("push", "--quiet", "origin", "main")
        _ = try await Git(root.path)("clone", "--quiet", remote.path, target.path)
        return try await Git(source.path)("rev-parse", "HEAD")
    }

    func commit(_ message: String, file: String, content: String, in repo: URL) async throws -> String {
        try write(content, to: file, in: repo)
        _ = try await Git(repo.path)("add", file)
        _ = try await Git(repo.path)("commit", "--quiet", "-m", message)
        return try await Git(repo.path)("rev-parse", "HEAD")
    }

    func write(_ content: String, to relativePath: String, in repo: URL) throws {
        let file = repo.appending(path: relativePath)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: file)
    }

    func state(of repo: URL) async throws -> String {
        let git = Git(repo.path)
        let branch = (try? await git("symbolic-ref", "--short", "HEAD")) ?? "DETACHED"
        let head = try await git("rev-parse", "HEAD")
        let status = try await git("status", "--porcelain")
        let diff = try await git("diff")
        let cached = try await git("diff", "--cached")
        return [branch, head, status, diff, cached].joined(separator: "\n--\n")
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

@Suite("Incremental Git bundle transfer for multi-Mac delegation")
struct DelegatedGitTransferTests {
    @Test("Transfers unpublished commits incrementally without leaking dirty state or touching target checkout")
    func incrementalExportImportRoundTrip() async throws {
        let repos = try TwoRepos()
        defer { repos.remove() }
        let base = try await repos.setupSharedBase()

        // Already-shared commit exports 0 bytes.
        let empty = try await DelegatedGitTransfer.exportIncrementalBundle(
            head: base, excluding: [base], in: repos.source.path)
        #expect(empty.isEmpty)
        #expect(await !DelegatedGitTransfer.hasUncommittedChanges(in: repos.source.path))

        // Create unpublished commit in source, then add staged, unstaged, and untracked dirty edits.
        let localCommit = try await repos.commit("feature", file: "feature.txt", content: "hello\n", in: repos.source)
        try repos.write("staged\n", to: "staged.txt", in: repos.source)
        _ = try await Git(repos.source.path)("add", "staged.txt")
        try repos.write("unstaged\n", to: "README.md", in: repos.source)
        try repos.write("SECRET=1\n", to: ".env", in: repos.source)

        #expect(try await DelegatedGitTransfer.headCommit(in: repos.source.path) == localCommit)
        #expect(await DelegatedGitTransfer.hasUncommittedChanges(in: repos.source.path))
        #expect(await DelegatedGitTransfer.hasCommit(localCommit, in: repos.source.path))
        #expect(await !DelegatedGitTransfer.hasCommit(localCommit, in: repos.target.path))

        // Ancestor of known commit also exports 0 bytes.
        let ancestorBundle = try await DelegatedGitTransfer.exportIncrementalBundle(
            head: base, excluding: [localCommit], in: repos.source.path)
        #expect(ancestorBundle.isEmpty)

        // Export incremental bundle excluding base (and ignore a commit only an unrelated host knows).
        let unknownKnown = String(repeating: "a", count: 40)
        let bundle = try await DelegatedGitTransfer.exportIncrementalBundle(
            head: localCommit, excluding: [base, unknownKnown], in: repos.source.path)
        #expect(!bundle.isEmpty)

        // Keep target dirty too so we prove import never alters its working tree or branch.
        try repos.write("target-dirty\n", to: "target-note.txt", in: repos.target)
        let targetBefore = try await repos.state(of: repos.target)

        let refName = "refs/ohm/results/task-1"
        let imported = try await DelegatedGitTransfer.importBundle(
            bundle, expectedHead: localCommit, intoRef: refName, in: repos.target.path)
        #expect(imported == localCommit)
        #expect(await DelegatedGitTransfer.hasCommit(localCommit, in: repos.target.path))
        #expect(try await Git(repos.target.path)("rev-parse", refName) == localCommit)
        #expect(try await repos.state(of: repos.target) == targetBefore)

        // Verify dirty source edits were never leaked into the imported commit.
        let filesInCommit = try await Git(repos.target.path)("ls-tree", "--name-only", "-r", localCommit)
        #expect(filesInCommit.split(separator: "\n").sorted() == ["README.md", "feature.txt"])

        // Diff stat reports the change cleanly.
        let stat = await DelegatedGitTransfer.diffStat(base: base, head: localCommit, in: repos.target.path)
        #expect(stat?.contains("1 file changed") == true)
        #expect(await DelegatedGitTransfer.diffStat(base: base, head: base, in: repos.target.path) == nil)
    }

    @Test("Fetches a commit from origin without modifying the working tree or current branch")
    func fetchCommitFromOrigin() async throws {
        let repos = try TwoRepos()
        defer { repos.remove() }
        _ = try await repos.setupSharedBase()

        let pushed = try await repos.commit(
            "upstream", file: "upstream.txt", content: "from origin\n", in: repos.source)
        _ = try await Git(repos.source.path)("push", "--quiet", "origin", "main")

        try repos.write("wip\n", to: "local.txt", in: repos.target)
        let targetBefore = try await repos.state(of: repos.target)
        #expect(await !DelegatedGitTransfer.hasCommit(pushed, in: repos.target.path))

        let fetched = await DelegatedGitTransfer.fetchCommitFromOrigin(pushed, in: repos.target.path)
        #expect(fetched)
        #expect(await DelegatedGitTransfer.hasCommit(pushed, in: repos.target.path))
        #expect(try await repos.state(of: repos.target) == targetBefore)

        let missing = String(repeating: "f", count: 40)
        #expect(await !DelegatedGitTransfer.fetchCommitFromOrigin(missing, in: repos.target.path))
        #expect(await !DelegatedGitTransfer.fetchCommitFromOrigin("--all", in: repos.target.path))
    }

    @Test("Rejects oversized bundles, tampered heads, invalid SHAs, and unsafe target refs")
    func rejectsInvalidInputsAndTamperedBundles() async throws {
        let repos = try TwoRepos()
        defer { repos.remove() }
        let base = try await repos.setupSharedBase()
        let commit = try await repos.commit(
            "work", file: "big.txt", content: String(repeating: "x", count: 4096), in: repos.source)

        // maxBytes enforcement.
        do {
            _ = try await DelegatedGitTransfer.exportIncrementalBundle(
                head: commit, excluding: [base], in: repos.source.path, maxBytes: 16)
            Issue.record("Expected bundleTooLarge error")
        } catch let failure as DelegatedGitTransfer.Failure {
            if case .bundleTooLarge(_, let maxBytes) = failure {
                #expect(maxBytes == 16)
            } else {
                Issue.record("Unexpected failure: \(failure)")
            }
        }

        let validBundle = try await DelegatedGitTransfer.exportIncrementalBundle(
            head: commit, excluding: [base], in: repos.source.path)

        // Wrong expectedHead rejected.
        await #expect(throws: DelegatedGitTransfer.Failure.headMismatch(expected: base)) {
            try await DelegatedGitTransfer.importBundle(
                validBundle, expectedHead: base, intoRef: "refs/ohm/results/bad", in: repos.target.path)
        }

        // Empty and corrupt bundles rejected.
        await #expect(throws: DelegatedGitTransfer.Failure.emptyBundle) {
            try await DelegatedGitTransfer.importBundle(
                Data(), expectedHead: commit, intoRef: "refs/ohm/results/empty", in: repos.target.path)
        }
        do {
            _ = try await DelegatedGitTransfer.importBundle(
                Data("not a git bundle".utf8), expectedHead: commit, intoRef: "refs/ohm/results/corrupt",
                in: repos.target.path)
            Issue.record("Expected bundleVerificationFailed error")
        } catch let failure as DelegatedGitTransfer.Failure {
            if case .bundleVerificationFailed = failure {
            } else {
                Issue.record("Unexpected failure: \(failure)")
            }
        }

        // Invalid SHAs rejected.
        let badSHAs = [
            "", "HEAD", String(repeating: "a", count: 39), String(repeating: "A", count: 40),
            "--upload-pack=sh", "\(commit)^{commit}", "\(commit)\n",
        ]
        for bad in badSHAs {
            #expect(!GitName.isCommitSHA(bad))
            #expect(await !DelegatedGitTransfer.hasCommit(bad, in: repos.source.path))
            #expect(await DelegatedGitTransfer.diffStat(base: bad, head: commit, in: repos.source.path) == nil)
            await #expect(throws: DelegatedGitTransfer.Failure.invalidCommitSHA(bad)) {
                try await DelegatedGitTransfer.exportIncrementalBundle(
                    head: bad, excluding: [], in: repos.source.path)
            }
            await #expect(throws: DelegatedGitTransfer.Failure.invalidCommitSHA(bad)) {
                try await DelegatedGitTransfer.exportIncrementalBundle(
                    head: commit, excluding: [bad], in: repos.source.path)
            }
        }

        // Unsafe target refs rejected.
        let badRefs = [
            "", "HEAD", "refs/heads/main", "refs/tags/v1", "refs/ohm/", "refs/ohm/../heads/main",
            "refs/ohm/results/a..b", "refs/ohm/results/bad ref", "refs/ohm/results/item.lock",
            "refs/ohm/results//double", "--upload-pack=sh",
        ]
        for badRef in badRefs {
            #expect(!GitName.isOhmRef(badRef))
            await #expect(throws: DelegatedGitTransfer.Failure.invalidRefName(badRef)) {
                try await DelegatedGitTransfer.importBundle(
                    validBundle, expectedHead: commit, intoRef: badRef, in: repos.target.path)
            }
        }
    }
}
