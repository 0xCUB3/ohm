import Foundation
import OhmCore
import Testing

@testable import OhmAgentRuntime

@Suite("What a folder says about itself")
struct WorkspaceFolderFactsTests {
    // MARK: - Actions - Repository

    @Test("A worktree shares the case-preserved web origin and the existing opaque digest")
    func worktreeOrigin() async throws {
        let root = URL(filePath: "/private/tmp/ohm-origin-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appending(path: "repo", directoryHint: .isDirectory)
        let tree = root.appending(path: "tree", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        let git = Git(repo.path)
        _ = try await git("init", "-q")
        _ = try await git("remote", "add", "origin", "https://user:secret@github.com/Team/Repo.git")
        _ = try await git("commit", "-qm", "root", "--allow-empty")
        _ = try await git("worktree", "add", "-q", "--detach", tree.path)
        let expected = try #require(ChatRepository(remoteURL: "git@github.com:Team/Repo"))
        for path in [repo.path, tree.path] {
            let folder = await WorkspaceFolderFacts.facts(of: path)
            let identity = await WorkspaceFolderFacts.identity(of: path)
            #expect(folder.repository == "aa7ca39ef62c4736836bc80cb1273e4e")
            #expect(identity.repositoryFingerprint == folder.repository)
            #expect(folder.webRepository == expected)
            #expect(identity.webRepository == expected)
        }
    }

    @Test(
        "Tells a repository by its host and path, and drops every name, password and token",
        arguments: [
            "https://github.com/Owner/Repo.git", "https://me:ghp_secret@github.com/owner/repo",
            "git@github.com:owner/repo.git", "ssh://git@github.com:22/owner/repo/", "github.com:owner/repo",
            "https://ghp_secret@github.com/owner/repo.git?token=x",
        ])
    func sameRepository(_ address: String) {
        #expect(WorkspaceFolderFacts.hosted(address) == "github.com/owner/repo")
    }

    @Test("A checkout, its worktree and another one of the same repository match, and other places don't")
    func matchesCheckouts() async throws {
        let root = URL(filePath: "/private/tmp/ohm-facts-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        func write(_ text: String, to path: String) throws {
            let file = root.appending(path: path)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        func config(_ url: String) -> String { "[core]\n\tbare = false\n[remote \"origin\"]\n\turl = \(url)\n" }
        try write(config("https://me:secret@example.com/a/b.git"), to: "one/.git/config")
        try write("../..", to: "one/.git/worktrees/two/commondir")
        try write("gitdir: \(root.path)/one/.git/worktrees/two", to: "two/.git")
        try write(config("git@example.com:a/b.git"), to: "three/.git/config")
        try write("# Rules", to: "three/AGENTS.md")
        try write(config("git@example.com:a/c.git"), to: "four/.git/config")
        try write(config("/Users/me/b.git"), to: "five/.git/config")
        try write("", to: "three/web/x")
        func key(_ path: String) -> String? { WorkspaceFolderFacts.repository(of: root.appending(path: path)) }
        let first = try #require(key("one"))
        #expect(key("two") == first && key("three") == first)
        #expect(!first.contains("example") && first.count == 32)
        #expect(key("four") != first && key("three/web") != first && key("five") == nil)
        #expect(await WorkspaceFolderFacts.facts(of: root.appending(path: "three").path).rules == ["AGENTS.md"])
    }

    @Test("Matches originless and mirrored checkouts by deterministic root commit, and rejects distinct repos")
    func matchesByRootCommitFallback() async throws {
        let root = URL(
            filePath: "/private/tmp/ohm-facts-root-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }

        func runGit(_ args: [String], in directory: URL) async throws -> String {
            try await Git(directory.path)(args)
        }

        let originlessA = root.appending(path: "originless-a", directoryHint: .isDirectory)
        let originlessB = root.appending(path: "originless-b", directoryHint: .isDirectory)
        let mirror = root.appending(path: "mirror", directoryHint: .isDirectory)
        let unrelated = root.appending(path: "unrelated", directoryHint: .isDirectory)
        let plain = root.appending(path: "plain", directoryHint: .isDirectory)
        for dir in [originlessA, plain] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        _ = try await runGit(["init", "-q", "-b", "main"], in: originlessA)
        try Data("hello\n".utf8).write(to: originlessA.appending(path: "README.md"))
        _ = try await runGit(["add", "README.md"], in: originlessA)
        _ = try await runGit(["commit", "-qm", "root"], in: originlessA)
        let expectedRoot = try await runGit(["rev-list", "--max-parents=0", "HEAD"], in: originlessA)

        // Second checkout with a different remote/origin name and no origin URL.
        _ = try await runGit(["clone", "-q", originlessA.path, originlessB.path], in: root)
        _ = try await runGit(["remote", "rename", "origin", "upstream"], in: originlessB)

        // Mirror checkout pointing at a different hosted origin URL.
        _ = try await runGit(["clone", "-q", originlessA.path, mirror.path], in: root)
        _ = try await runGit(["remote", "set-url", "origin", "https://gitlab.example/team/repo.git"], in: mirror)

        // Unrelated repo with a different root commit.
        try FileManager.default.createDirectory(at: unrelated, withIntermediateDirectories: true)
        _ = try await runGit(["init", "-q", "-b", "main"], in: unrelated)
        try Data("other\n".utf8).write(to: unrelated.appending(path: "OTHER.md"))
        _ = try await runGit(["add", "OTHER.md"], in: unrelated)
        _ = try await runGit(["commit", "-qm", "other-root"], in: unrelated)

        // Give originlessA a hosted origin to verify mirror fallback when both origins differ.
        _ = try await runGit(["remote", "add", "origin", "https://github.com/team/repo.git"], in: originlessA)

        let factsA = await WorkspaceFolderFacts.identity(of: originlessA.path)
        let factsB = await WorkspaceFolderFacts.identity(of: originlessB.path)
        let factsMirror = await WorkspaceFolderFacts.identity(of: mirror.path)
        let factsUnrelated = await WorkspaceFolderFacts.identity(of: unrelated.path)
        let factsPlain = await WorkspaceFolderFacts.identity(of: plain.path)

        #expect(factsA.repositoryFingerprint != nil)
        #expect(factsB.repositoryFingerprint == nil)
        #expect(factsMirror.repositoryFingerprint != nil)
        #expect(factsA.repositoryFingerprint != factsMirror.repositoryFingerprint)
        #expect(factsA.rootCommitSHA == expectedRoot)
        #expect(factsB.rootCommitSHA == expectedRoot)
        #expect(factsMirror.rootCommitSHA == expectedRoot)
        #expect(factsUnrelated.rootCommitSHA != expectedRoot)
        #expect(factsPlain.repositoryFingerprint == nil && factsPlain.rootCommitSHA == nil)

        #expect(factsA.matchesRepository(factsB))
        #expect(factsA.matchesRepository(factsMirror))
        #expect(factsB.matchesRepository(factsMirror))
        #expect(!factsA.matchesRepository(factsUnrelated))
        #expect(!factsB.matchesRepository(factsUnrelated))
        #expect(!factsA.matchesRepository(factsPlain))
        #expect(!factsPlain.matchesRepository(factsPlain))

        // Origin-only match still succeeds when rootCommitSHA is unavailable.
        let originOnly1 = WorkspaceFolderFacts(repositoryFingerprint: "abc123", rootCommitSHA: nil)
        let originOnly2 = WorkspaceFolderFacts(repositoryFingerprint: "abc123", rootCommitSHA: nil)
        #expect(originOnly1.matchesRepository(originOnly2))
    }
}
